import SwiftUI

@main
struct GostaApp: App {
    @StateObject private var backend = BackendService()
    @State private var workingDir: String?
    @State private var toolbarConfigManager: ToolbarConfigManager?
    @State private var toolbarController: FloatingToolbarController?
    @State private var gitWindowController: GitWindowController?

    var body: some Scene {
        WindowGroup {
            Group {
                if let dir = workingDir {
                    ContentView(
                        workingDir: dir,
                        toolbarController: toolbarController,
                        gitWindowController: gitWindowController
                    )
                    .environmentObject(backend)
                    .onAppear {
                        backend.start()
                        setupToolbar(for: dir)
                        setupGitWindow(for: dir)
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
}
