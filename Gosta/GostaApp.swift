import SwiftUI

@main
struct GostaApp: App {
    @StateObject private var backend = BackendService()
    @State private var workingDir: String?
    @State private var toolbarConfigManager: ToolbarConfigManager?
    @State private var toolbarController: FloatingToolbarController?
    @State private var gitWindowController: GitWindowController?
    @State private var browserWindowController: BrowserWindowController?

    var body: some Scene {
        WindowGroup {
            Group {
                if let dir = workingDir {
                    ContentView(
                        workingDir: dir,
                        toolbarController: toolbarController,
                        gitWindowController: gitWindowController,
                        browserWindowController: browserWindowController
                    )
                    .environmentObject(backend)
                    .onAppear {
                        backend.start()
                        setupToolbar(for: dir)
                        setupGitWindow(for: dir)
                        setupBrowser(for: dir)
                        setupBrowserEval()
                    }
                } else {
                    FolderPickerView(onSelect: { dir in
                        workingDir = dir
                    })
                }
            }
            .frame(minWidth: 700, minHeight: 500)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 900, height: 700)
    }

    private func setupToolbar(for dir: String) {
        let manager = ToolbarConfigManager(workingDir: dir)
        toolbarConfigManager = manager
        toolbarController = FloatingToolbarController(
            configManager: manager,
            workingDir: dir,
            onPrompt: { prompt in
                backend.send(prompt: prompt, workingDir: dir)
            }
        )
    }

    private func setupGitWindow(for dir: String) {
        gitWindowController = GitWindowController(
            workingDir: dir,
            onPrompt: { prompt in
                backend.send(prompt: prompt, workingDir: dir)
            }
        )
    }

    private func setupBrowser(for dir: String) {
        browserWindowController = BrowserWindowController(
            workingDir: dir,
            onPrompt: { prompt in
                backend.send(prompt: prompt, workingDir: dir)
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
            browser.browserState.evaluateJS(code) { result, error in
                DispatchQueue.main.async {
                    self.backend.sendBrowserEvalResult(evalId: evalId, result: result, error: error)
                }
            }
        }
    }
}
