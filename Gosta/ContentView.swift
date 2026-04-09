import SwiftUI

struct ContentView: View {
    @EnvironmentObject var backend: BackendService
    @State private var input = ""
    @State var workingDir: String
    @State private var showingLog = false
    @State private var lastSentURL: String?
    var browserWindowController: BrowserWindowController?
    @ObservedObject var browserState: BrowserState

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            toolbar

            Divider()

            if showingLog {
                logPanel
                Divider()
            }

            // Messages
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(backend.messages) { message in
                            MessageView(message: message)
                                .id(message.id)
                        }

                        if backend.isProcessing {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.7)
                                Text("Thinking...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .id("spinner")
                        }
                    }
                    .padding(.vertical, 16)
                }
                .onChange(of: backend.messages.count) { _, _ in
                    withAnimation {
                        if backend.isProcessing {
                            proxy.scrollTo("spinner")
                        } else if let lastId = backend.messages.last?.id {
                            proxy.scrollTo(lastId)
                        }
                    }
                }
            }

            Divider()

            // Selected element indicator
            if let el = browserState.selectedElement {
                HStack(spacing: 6) {
                    Image(systemName: "cursorarrow.click.2")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                    Text("\(el.tagName)")
                        .fontWeight(.medium)
                    if !el.textPreview.isEmpty {
                        Text("— \(el.textPreview.prefix(60))")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer()
                    Button(action: { browserState.selectedElement = nil }) {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color(.controlBackgroundColor))
            }

            // Input
            inputBar
        }
        .background(Color(.windowBackgroundColor))
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack {
            Button(action: { browserWindowController?.toggle() }) {
                Image(systemName: "globe")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle browser")

            Spacer()

            Button(action: clearContext) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear conversation")
            .disabled(backend.messages.isEmpty)

            Button(action: { showingLog.toggle() }) {
                Image(systemName: "ladybug")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle debug log")

            Circle()
                .fill(backend.isConnected ? .green : .red)
                .frame(width: 8, height: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Input

    @FocusState private var inputFocused: Bool

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask Claude...", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...5)
                .focused($inputFocused)
                .onSubmit {
                    if !NSEvent.modifierFlags.contains(.shift) {
                        sendMessage()
                    }
                }

            if backend.isProcessing {
                Button(action: { backend.abort() }) {
                    Image(systemName: "stop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: sendMessage) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .contentShape(Rectangle())
        .onTapGesture { inputFocused = true }
    }

    // MARK: - Debug log

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Debug Log")
                    .font(.caption)
                    .fontWeight(.semibold)
                Spacer()
                Button("Refresh") {
                    // Force view update
                    showingLog = false
                    DispatchQueue.main.async { showingLog = true }
                }
                .font(.caption)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            ScrollView {
                Text(backend.logContents)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            .frame(maxHeight: 200)
            .padding(.bottom, 8)
        }
        .background(Color(.controlBackgroundColor))
    }

    private func sendMessage() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        input = ""

        var browserContext: [String: Any]?
        guard let browser = browserWindowController, browser.isVisible else {
            backend.send(prompt: trimmed, workingDir: workingDir)
            return
        }

        let currentURL = browser.browserState.currentURL?.absoluteString ?? ""
        browserContext = [
            "open": true,
            "url": currentURL,
            "title": browser.browserState.pageTitle
        ]
        if let prev = lastSentURL, prev != currentURL {
            browserContext?["previousURL"] = prev
            let short = URL(string: currentURL)?.host ?? currentURL
            backend.messages.append(ChatMessage(role: .system, content: "Navigated to \(short)"))
        }
        lastSentURL = currentURL
        if let el = browser.browserState.selectedElement {
            browserContext?["selectedElement"] = [
                "selector": el.selector,
                "tagName": el.tagName,
                "outerHTML": el.outerHTML
            ]
            browser.browserState.selectedElement = nil
        }

        // Auto-screenshot: capture the current page before sending
        let screenshotPath = "/tmp/gosta-auto-screenshot.png"
        browserState.takeScreenshot(to: screenshotPath) { path, _ in
            DispatchQueue.main.async {
                if let path {
                    browserContext?["screenshotPath"] = path
                }
                self.backend.send(prompt: trimmed, workingDir: self.workingDir, browserContext: browserContext)
            }
        }
    }

    private func clearContext() {
        backend.messages.removeAll()
        backend.resetSession()
        lastSentURL = nil
    }
}
