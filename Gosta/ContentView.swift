import SwiftUI

struct ContentView: View {
    @EnvironmentObject var backend: BackendService
    @State private var input = ""
    @State var workingDir: String
    @State private var showingLog = false
    var toolbarController: FloatingToolbarController?
    var gitWindowController: GitWindowController?
    var browserWindowController: BrowserWindowController?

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

            // Input
            inputBar
        }
        .background(Color(.windowBackgroundColor))
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack {
            Button(action: changeFolder) {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text(URL(fileURLWithPath: workingDir).lastPathComponent)
                        .fontWeight(.medium)
                    Text(workingDir)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Change project folder")

            Spacer()

            Button(action: { browserWindowController?.toggle() }) {
                Image(systemName: "globe")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle browser")

            Button(action: { gitWindowController?.toggle() }) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle git window")

            Button(action: { toolbarController?.toggle() }) {
                Image(systemName: "hammer")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle command toolbar")

            Button(action: { showingLog.toggle() }) {
                Image(systemName: "ladybug")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle debug log")

            Circle()
                .fill(backend.isConnected ? .green : .red)
                .frame(width: 8, height: 8)
            Text(backend.isConnected ? "Connected" : "Disconnected")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Input

    private var inputBar: some View {
        HStack(spacing: 12) {
            TextField("Ask Claude...", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...5)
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
        if let browser = browserWindowController, browser.isVisible {
            browserContext = [
                "open": true,
                "url": browser.browserState.currentURL?.absoluteString ?? "",
                "title": browser.browserState.pageTitle
            ]
        }

        backend.send(prompt: trimmed, workingDir: workingDir, browserContext: browserContext)
    }

    private func changeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: workingDir)
        panel.message = "Choose a project folder"
        panel.prompt = "Open"

        if panel.runModal() == .OK, let url = panel.url {
            workingDir = url.path
            FolderPickerView.saveRecent(url.path)
            gitWindowController?.updateWorkingDir(url.path)
            browserWindowController?.updateWorkingDir(url.path)
        }
    }
}
