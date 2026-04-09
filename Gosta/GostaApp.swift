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
        backend.onBrowserEval = { evalId, code in
            guard browser.isVisible else {
                self.backend.sendBrowserEvalResult(evalId: evalId, result: nil, error: "Browser window is not open")
                return
            }
            self.browserState.evaluateJS(code) { result, error in
                DispatchQueue.main.async {
                    self.backend.sendBrowserEvalResult(evalId: evalId, result: result, error: error)
                }
            }
        }
    }
}
