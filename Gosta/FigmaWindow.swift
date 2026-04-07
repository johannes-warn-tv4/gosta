import SwiftUI
import AppKit

// MARK: - Window Controller

final class FigmaWindowController: ObservableObject {
    private var window: NSWindow?
    private var onPrompt: (String) -> Void

    @Published var isVisible = false

    init(onPrompt: @escaping (String) -> Void) {
        self.onPrompt = onPrompt
    }

    func toggle() {
        if let window, window.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if window == nil {
            createWindow()
        }
        window?.makeKeyAndOrderFront(nil)
        isVisible = true
    }

    func hide() {
        window?.orderOut(nil)
        isVisible = false
    }

    private func createWindow() {
        let content = FigmaWindowView(onPrompt: onPrompt)
        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Figma"
        window.contentView = hostingView
        window.isMovableByWindowBackground = false

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.maxX - 820
            let y = screen.visibleFrame.maxY - 420
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        self.window = window
    }
}

// MARK: - Figma URL Parsing

struct FigmaURLInfo {
    let fileKey: String
    let nodeId: String?

    /// Parse a Figma URL like:
    /// figma.com/design/:fileKey/:fileName?node-id=1-234
    /// figma.com/file/:fileKey/:fileName?node-id=1-234
    static func parse(_ urlString: String) -> FigmaURLInfo? {
        guard let url = URL(string: urlString),
              let host = url.host,
              host.contains("figma.com") else { return nil }

        let pathComponents = url.pathComponents // ["/" , "design", fileKey, ...]
        guard pathComponents.count >= 3 else { return nil }

        let type = pathComponents[1] // "design", "file", "board", etc.
        guard ["design", "file", "board", "proto"].contains(type) else { return nil }

        let fileKey: String
        // Handle branch URLs: /design/:fileKey/branch/:branchKey/...
        if pathComponents.count >= 5 && pathComponents[3] == "branch" {
            fileKey = pathComponents[4]
        } else {
            fileKey = pathComponents[2]
        }

        // Parse node-id from query: ?node-id=1-234 → "1:234"
        let nodeId: String? = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "node-id" })?
            .value?
            .replacingOccurrences(of: "-", with: ":")

        return FigmaURLInfo(fileKey: fileKey, nodeId: nodeId)
    }
}

// MARK: - Figma API

struct FigmaNode: Identifiable {
    let id: String
    let name: String
    let type: String
    let width: Double?
    let height: Double?
}

@MainActor
class FigmaViewModel: ObservableObject {
    @Published var urlInput = ""
    @Published var token: String = UserDefaults.standard.string(forKey: "figmaToken") ?? ""
    @Published var screenshot: NSImage?
    @Published var nodeName: String?
    @Published var nodeType: String?
    @Published var nodeSize: String?
    @Published var isLoading = false
    @Published var error: String?

    func saveToken() {
        UserDefaults.standard.set(token, forKey: "figmaToken")
    }

    func fetch() async {
        guard let info = FigmaURLInfo.parse(urlInput) else {
            error = "Invalid Figma URL"
            return
        }
        guard !token.isEmpty else {
            error = "Please enter a Figma personal access token"
            return
        }

        saveToken()
        isLoading = true
        error = nil
        screenshot = nil
        nodeName = nil
        nodeType = nil
        nodeSize = nil

        do {
            // Fetch node metadata
            if let nodeId = info.nodeId {
                try await fetchNodeMetadata(fileKey: info.fileKey, nodeId: nodeId)
            }

            // Fetch rendered image
            try await fetchScreenshot(fileKey: info.fileKey, nodeId: info.nodeId)
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    private func fetchNodeMetadata(fileKey: String, nodeId: String) async throws {
        let urlStr = "https://api.figma.com/v1/files/\(fileKey)/nodes?ids=\(nodeId)"
        guard let url = URL(string: urlStr) else { return }

        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-Figma-Token")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "Figma", code: statusCode,
                         userInfo: [NSLocalizedDescriptionKey: "Figma API returned status \(statusCode)"])
        }

        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let nodes = json["nodes"] as? [String: Any],
           let nodeData = nodes.values.first as? [String: Any],
           let document = nodeData["document"] as? [String: Any] {
            nodeName = document["name"] as? String
            nodeType = document["type"] as? String
            if let bbox = document["absoluteBoundingBox"] as? [String: Any] {
                let w = bbox["width"] as? Double ?? 0
                let h = bbox["height"] as? Double ?? 0
                nodeSize = "\(Int(w)) × \(Int(h))"
            }
        }
    }

    private func fetchScreenshot(fileKey: String, nodeId: String?) async throws {
        var urlStr = "https://api.figma.com/v1/images/\(fileKey)?format=png&scale=2"
        if let nodeId = nodeId {
            urlStr += "&ids=\(nodeId)"
        }
        guard let url = URL(string: urlStr) else { return }

        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-Figma-Token")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "Figma", code: statusCode,
                         userInfo: [NSLocalizedDescriptionKey: "Figma API returned status \(statusCode)"])
        }

        // The images endpoint returns { images: { "nodeId": "https://..." } }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = json["images"] as? [String: String],
              let imageUrl = images.values.first,
              let imgUrl = URL(string: imageUrl) else {
            throw NSError(domain: "Figma", code: 0,
                         userInfo: [NSLocalizedDescriptionKey: "No image returned from Figma"])
        }

        // Download the actual image
        let (imgData, _) = try await URLSession.shared.data(from: imgUrl)
        if let image = NSImage(data: imgData) {
            screenshot = image
        }
    }
}

// MARK: - View

struct FigmaWindowView: View {
    var onPrompt: (String) -> Void
    @StateObject private var viewModel = FigmaViewModel()

    var body: some View {
        VStack(spacing: 0) {
            // Header
            header
            Divider()

            // Content
            if viewModel.isLoading {
                Spacer()
                ProgressView("Fetching from Figma...")
                Spacer()
            } else if let error = viewModel.error {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(error)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else if let screenshot = viewModel.screenshot {
                designView(screenshot: screenshot)
            } else {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Paste a Figma URL above to get started")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .background(Color(.windowBackgroundColor))
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                TextField("Paste Figma URL...", text: $viewModel.urlInput)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { Task { await viewModel.fetch() } }

                Button("Fetch") {
                    Task { await viewModel.fetch() }
                }
                .disabled(viewModel.urlInput.isEmpty || viewModel.token.isEmpty)
            }

            HStack(spacing: 8) {
                Image(systemName: "key")
                    .foregroundStyle(.secondary)
                SecureField("Figma personal access token", text: $viewModel.token)
                    .textFieldStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                    .onChange(of: viewModel.token) { _, _ in viewModel.saveToken() }
            }
        }
        .padding(12)
    }

    private func designView(screenshot: NSImage) -> some View {
        VStack(spacing: 0) {
            // Metadata bar
            if viewModel.nodeName != nil || viewModel.nodeSize != nil {
                HStack(spacing: 16) {
                    if let name = viewModel.nodeName {
                        Label(name, systemImage: "square.on.square")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    if let type = viewModel.nodeType {
                        Text(type)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.controlBackgroundColor))
                            .cornerRadius(4)
                    }
                    if let size = viewModel.nodeSize {
                        Label(size, systemImage: "ruler")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Send to Claude") {
                        sendToClaudePrompt()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }

            // Screenshot
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: screenshot)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(16)
            }
        }
    }

    private func sendToClaudePrompt() {
        var parts: [String] = []
        parts.append("I'm looking at a Figma design:")
        parts.append("URL: \(viewModel.urlInput)")
        if let name = viewModel.nodeName {
            parts.append("Component: \(name)")
        }
        if let type = viewModel.nodeType {
            parts.append("Type: \(type)")
        }
        if let size = viewModel.nodeSize {
            parts.append("Size: \(size)")
        }
        parts.append("")
        parts.append("Please help me implement this design in code.")
        onPrompt(parts.joined(separator: "\n"))
    }
}
