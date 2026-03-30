import SwiftUI

@main
struct GostaApp: App {
    @StateObject private var backend = BackendService()
    @State private var workingDir: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if let dir = workingDir {
                    ContentView(workingDir: dir)
                        .environmentObject(backend)
                        .onAppear { backend.start() }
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
}
