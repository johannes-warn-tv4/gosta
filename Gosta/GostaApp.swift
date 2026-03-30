import SwiftUI

@main
struct GostaApp: App {
    @StateObject private var backend = BackendService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(backend)
                .frame(minWidth: 700, minHeight: 500)
                .onAppear {
                    backend.start()
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 900, height: 700)
    }
}
