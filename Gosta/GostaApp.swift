import SwiftUI

private let workingDir = "/tmp/gosta"

@main
struct GostaApp: App {
    @StateObject private var backend = BackendService()
    @StateObject private var browserState = BrowserState()
    @State private var browserWindowController: BrowserWindowController?

    var body: some Scene {
        WindowGroup {
            ContentView(
                workingDir: workingDir,
                browserWindowController: browserWindowController,
                browserState: browserState
            )
            .environmentObject(backend)
            .onAppear {
                // Ensure working directory exists
                try? FileManager.default.createDirectory(atPath: workingDir, withIntermediateDirectories: true)
                backend.start()
                setupBrowser()
                setupBrowserEval()
                browserWindowController?.show()
                browserState.navigate(to: "https://tv4play.se")
            }
            .frame(minWidth: 340, minHeight: 400)
            .onOpenURL { url in
                guard url.pathExtension == "gosta-website" else { return }
                do {
                    try browserState.loadProject(from: url.path)
                    browserWindowController?.show()
                } catch {
                    print("[gosta] Failed to open project: \(error)")
                }
            }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 400, height: 700)
    }

    private func setupBrowser() {
        browserWindowController = BrowserWindowController(
            browserState: browserState,
            workingDir: workingDir,
            onPrompt: { prompt in
                backend.send(prompt: prompt, workingDir: workingDir)
            }
        )
    }

    private func setupBrowserEval() {
        guard let browser = browserWindowController else { return }
        backend.onBrowserEval = { reqId, code in
            guard browser.isVisible else {
                self.backend.sendBrowserResult(reqId: reqId, result: nil, error: "Browser window is not open")
                return
            }
            self.browserState.evaluateJS(code) { result, error in
                DispatchQueue.main.async {
                    self.backend.sendBrowserResult(reqId: reqId, result: result, error: error)
                }
            }
        }
        backend.onBrowserScreenshot = { reqId, path in
            guard browser.isVisible else {
                self.backend.sendBrowserResult(reqId: reqId, result: nil, error: "Browser window is not open")
                return
            }
            self.browserState.takeScreenshot(to: path) { resultPath, error in
                DispatchQueue.main.async {
                    self.backend.sendBrowserResult(reqId: reqId, result: resultPath, error: error)
                }
            }
        }
        backend.onBrowserSetCSS = { reqId, css in
            guard browser.isVisible else {
                self.backend.sendBrowserResult(reqId: reqId, result: nil, error: "Browser window is not open")
                return
            }
            self.browserState.setSessionCSS(css)
            self.backend.sendBrowserResult(reqId: reqId, result: "ok", error: nil)
        }
        backend.onBrowserAddScript = { reqId, name, code in
            guard browser.isVisible else {
                self.backend.sendBrowserResult(reqId: reqId, result: nil, error: "Browser window is not open")
                return
            }
            self.browserState.addScript(name: name, code: code)
            self.backend.sendBrowserResult(reqId: reqId, result: "ok", error: nil)
        }
    }
}
