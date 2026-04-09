import Foundation
import Combine
import os

private let log = Logger(subsystem: "com.gosta.app", category: "backend")

/// Log file for debugging — viewable in-app and via `cat /tmp/gosta.log`
private let logFile = URL(fileURLWithPath: "/tmp/gosta.log")

private func glog(_ message: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
    log.info("\(message)")
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logFile.path) {
            if let handle = try? FileHandle(forWritingTo: logFile) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            }
        } else {
            try? data.write(to: logFile)
        }
    }
}

/// Manages the Node.js backend process and WebSocket connection.
final class BackendService: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isConnected = false
    @Published var isProcessing = false
    @Published var statusLog: [String] = []

    /// Callbacks for browser MCP tool requests.
    /// Set by GostaApp to bridge to BrowserState.
    var onBrowserEval: ((_ reqId: String, _ code: String) -> Void)?
    var onBrowserScreenshot: ((_ reqId: String, _ path: String) -> Void)?
    var onBrowserSetCSS: ((_ reqId: String, _ css: String) -> Void)?
    var onBrowserAddScript: ((_ reqId: String, _ name: String, _ code: String) -> Void)?

    private var nodeProcess: Process?
    private var webSocket: URLSessionWebSocketTask?
    private let port: Int = {
        // Pick a random available port
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        addr.sin_port = 0 // let OS pick
        var addrCopy = addr
        let bindResult = withUnsafePointer(to: &addrCopy) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return 9876 }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &addrCopy) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &len)
            }
        }
        return Int(addrCopy.sin_port.bigEndian)
    }()
    private var currentQueryId: String?

    func start() {
        // Clear log file
        try? "".write(to: logFile, atomically: true, encoding: .utf8)

        glog("Gösta starting up...")
        startNodeProcess()
        // Give Node a moment to bind the port, then connect
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.connectWebSocket()
        }
    }

    func stop() {
        webSocket?.cancel(with: .goingAway, reason: nil)
        nodeProcess?.terminate()
        nodeProcess = nil
    }

    /// Read the log file contents for display
    var logContents: String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? "(no log)"
    }

    // MARK: - Send a prompt

    func send(prompt: String, workingDir: String, browserContext: [String: Any]? = nil) {
        let id = UUID().uuidString
        currentQueryId = id

        let userMsg = ChatMessage(role: .user, content: prompt)
        DispatchQueue.main.async { self.messages.append(userMsg) }
        DispatchQueue.main.async { self.isProcessing = true }

        var payload: [String: Any] = [
            "type": "query",
            "id": id,
            "prompt": prompt,
            "workingDir": workingDir
        ]
        if let browserContext {
            payload["browserContext"] = browserContext
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }

        glog("Sending query: \(prompt.prefix(80))...")

        webSocket?.send(.string(json)) { error in
            if let error {
                glog("WebSocket send error: \(error)")
            }
        }
    }

    func sendBrowserResult(reqId: String, result: String?, error: String?) {
        var payload: [String: Any] = [
            "type": "browser_result",
            "reqId": reqId
        ]
        if let error {
            payload["error"] = error
        } else {
            payload["result"] = result ?? "undefined"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webSocket?.send(.string(json)) { _ in }
    }

    func resetSession() {
        let payload: [String: Any] = ["type": "reset"]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webSocket?.send(.string(json)) { _ in }
    }

    func abort() {
        guard let id = currentQueryId else { return }
        let payload: [String: Any] = ["type": "abort", "id": id]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webSocket?.send(.string(json)) { _ in }
        DispatchQueue.main.async { self.isProcessing = false }
    }

    // MARK: - Node.js process

    private func startNodeProcess() {
        let process = Process()

        // Find node
        let nodePath = findNode()
        glog("Node path: \(nodePath)")
        glog("Node exists: \(FileManager.default.fileExists(atPath: nodePath))")

        process.executableURL = URL(fileURLWithPath: nodePath)

        // Find the backend script
        let backendScript = findBackendScript()
        glog("Backend script: \(backendScript)")
        glog("Script exists: \(FileManager.default.fileExists(atPath: backendScript))")

        process.arguments = [backendScript, String(port)]

        // Pipe stdin so Node exits when we die (EOF = parent gone)
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe

        // Capture stderr so we can see Node's output
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        // Read Node stderr in background
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let str = String(data: data, encoding: .utf8) {
                glog("[node stderr] \(str.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }

        do {
            try process.run()
            nodeProcess = process
            glog("Node process started (pid \(process.processIdentifier))")

            // Monitor if it exits immediately
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                if !process.isRunning {
                    glog("Node process exited early! status: \(process.terminationStatus)")
                }
            }
        } catch {
            glog("FAILED to start node: \(error)")
        }
    }

    private func findNode() -> String {
        // 1. Bundled Node 22 in app resources (preferred — known to work with SDK)
        if let bundledNode = Bundle.main.path(forResource: "node", ofType: nil, inDirectory: "backend/node-bin") {
            glog("Using bundled node: \(bundledNode)")
            return bundledNode
        }

        // 2. Dev fallback: bundled node next to project
        let projectBundled = "/Users/johannes.warn/Desktop/Gosta/backend/node-bin/node"
        if FileManager.default.fileExists(atPath: projectBundled) {
            glog("Using project bundled node: \(projectBundled)")
            return projectBundled
        }

        glog("WARNING: Bundled node not found, falling back to system node")

        // 3. System node as last resort
        let paths = [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node"
        ]
        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                glog("Using system node: \(path)")
                return path
            }
        }

        glog("ERROR: No node found anywhere!")
        return "/usr/local/bin/node"
    }

    private func findBackendScript() -> String {
        // 1. Check app bundle
        if let bundled = Bundle.main.path(forResource: "server", ofType: "js", inDirectory: "backend") {
            glog("Found backend in bundle: \(bundled)")
            return bundled
        }
        glog("Not found in bundle. Bundle path: \(Bundle.main.bundlePath)")

        // 2. Check relative to bundle (for dev builds where backend is next to .app)
        let bundleParent = URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
        let nearBundle = bundleParent
            .appendingPathComponent("backend/server.js")
            .path
        glog("Checking near bundle: \(nearBundle)")
        if FileManager.default.fileExists(atPath: nearBundle) {
            return nearBundle
        }

        // 3. Hardcoded project path fallback for development
        let projectPath = "/Users/johannes.warn/Desktop/Gosta/backend/server.js"
        glog("Falling back to project path: \(projectPath)")
        return projectPath
    }

    // MARK: - WebSocket

    private func connectWebSocket() {
        let url = URL(string: "ws://localhost:\(port)")!
        glog("Connecting WebSocket to \(url)...")

        let session = URLSession(configuration: .default)
        webSocket = session.webSocketTask(with: url)
        webSocket?.resume()

        // Don't set connected until we actually receive or successfully send
        // Try a ping to verify connection
        webSocket?.sendPing { [weak self] error in
            if let error {
                glog("WebSocket ping failed: \(error)")
                DispatchQueue.main.async { self?.isConnected = false }
            } else {
                glog("WebSocket connected successfully!")
                DispatchQueue.main.async { self?.isConnected = true }
            }
        }

        receiveMessage()
    }

    private func receiveMessage() {
        webSocket?.receive { [weak self] result in
            guard let self else { return }

            switch result {
            case .success(let msg):
                if case .string(let text) = msg {
                    glog("Received: \(text.prefix(200))")
                    self.handleBackendMessage(text)
                }
                self.receiveMessage() // Keep listening

            case .failure(let error):
                glog("WebSocket receive error: \(error)")
                DispatchQueue.main.async { self.isConnected = false }
            }
        }
    }

    private func handleBackendMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }

        // Browser tool requests
        if type == "browser_eval" {
            let reqId = json["reqId"] as? String ?? ""
            let code = json["code"] as? String ?? ""
            DispatchQueue.main.async {
                if let handler = self.onBrowserEval {
                    handler(reqId, code)
                } else {
                    self.sendBrowserResult(reqId: reqId, result: nil, error: "Browser is not available")
                }
            }
            return
        }

        if type == "browser_screenshot" {
            let reqId = json["reqId"] as? String ?? ""
            let path = json["path"] as? String ?? "/tmp/gosta-screenshot.png"
            DispatchQueue.main.async {
                if let handler = self.onBrowserScreenshot {
                    handler(reqId, path)
                } else {
                    self.sendBrowserResult(reqId: reqId, result: nil, error: "Browser is not available")
                }
            }
            return
        }

        if type == "browser_set_css" {
            let reqId = json["reqId"] as? String ?? ""
            let css = json["css"] as? String ?? ""
            DispatchQueue.main.async {
                if let handler = self.onBrowserSetCSS {
                    handler(reqId, css)
                } else {
                    self.sendBrowserResult(reqId: reqId, result: nil, error: "Browser is not available")
                }
            }
            return
        }

        if type == "browser_add_script" {
            let reqId = json["reqId"] as? String ?? ""
            let name = json["name"] as? String ?? ""
            let code = json["code"] as? String ?? ""
            DispatchQueue.main.async {
                if let handler = self.onBrowserAddScript {
                    handler(reqId, name, code)
                } else {
                    self.sendBrowserResult(reqId: reqId, result: nil, error: "Browser is not available")
                }
            }
            return
        }

        DispatchQueue.main.async {
            switch type {
            case "message":
                if let message = json["message"] as? [String: Any] {
                    self.processAgentMessage(message)
                }

            case "done":
                self.isProcessing = false

            case "error":
                let errorText = json["error"] as? String ?? "Unknown error"
                self.messages.append(ChatMessage(role: .assistant, content: "Error: \(errorText)"))
                self.isProcessing = false

            default:
                break
            }
        }
    }

    private func processAgentMessage(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }

        switch type {
        case "system":
            break

        case "assistant":
            // message.message.content contains text and tool_use blocks
            guard let innerMsg = message["message"] as? [String: Any],
                  let content = innerMsg["content"] as? [[String: Any]] else { return }

            for block in content {
                let blockType = block["type"] as? String ?? ""

                if blockType == "text", let text = block["text"] as? String, !text.isEmpty {
                    // Append to last assistant message if consecutive text
                    if let last = messages.last, last.role == .assistant, last.toolName == nil {
                        messages[messages.count - 1].content += text
                    } else {
                        messages.append(ChatMessage(role: .assistant, content: text))
                    }
                }

                if blockType == "tool_use" {
                    let toolName = block["name"] as? String ?? "Unknown"
                    var toolInput = ""

                    // Extract a meaningful summary of the tool input
                    if let input = block["input"] as? [String: Any] {
                        if let cmd = input["command"] as? String {
                            toolInput = cmd
                        } else if let path = input["file_path"] as? String {
                            toolInput = path
                        } else if let pattern = input["pattern"] as? String {
                            toolInput = pattern
                        } else if let prompt = input["prompt"] as? String {
                            toolInput = String(prompt.prefix(100))
                        } else {
                            // Generic: show first string value
                            for (key, val) in input {
                                if let s = val as? String {
                                    toolInput = "\(key): \(s.prefix(80))"
                                    break
                                }
                            }
                        }
                    }

                    // Detect image file reads for inline preview
                    var imgPath: String?
                    if toolName == "Read",
                       let input = block["input"] as? [String: Any],
                       let path = input["file_path"] as? String,
                       path.hasSuffix(".png") || path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") || path.hasSuffix(".webp") {
                        imgPath = path
                    }

                    messages.append(ChatMessage(
                        role: .tool,
                        content: toolInput.isEmpty ? toolName : toolInput,
                        toolName: toolName,
                        imagePath: imgPath
                    ))
                }
            }

        case "user":
            // Tool results — message.message.content contains tool_result blocks
            guard let innerMsg = message["message"] as? [String: Any],
                  let content = innerMsg["content"] as? [[String: Any]] else { return }

            for block in content {
                if block["type"] as? String == "tool_result" {
                    // Content can be a string or an array of content blocks
                    let resultContent: String
                    if let str = block["content"] as? String {
                        resultContent = str
                    } else if let parts = block["content"] as? [[String: Any]] {
                        resultContent = parts.compactMap { $0["text"] as? String }.joined()
                    } else {
                        resultContent = ""
                    }

                    // Truncate long outputs
                    let truncated = resultContent.count > 500
                        ? String(resultContent.prefix(500)) + "\n... (truncated)"
                        : resultContent

                    if !truncated.isEmpty {
                        messages.append(ChatMessage(
                            role: .toolResult,
                            content: truncated,
                            isCollapsed: resultContent.count > 200
                        ))
                    }
                }
            }

        case "result":
            // Final result — don't duplicate if it matches the last assistant message
            if let resultText = message["result"] as? String, !resultText.isEmpty {
                if let last = messages.last, last.role == .assistant, last.content == resultText {
                    // Already shown, skip
                } else {
                    messages.append(ChatMessage(role: .assistant, content: resultText))
                }
            }

        default:
            glog("Unhandled message type: \(type)")
        }
    }

    deinit {
        stop()
    }
}
