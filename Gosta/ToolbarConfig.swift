import Foundation
import Combine

/// Represents the `.gosta/toolbar.json` config
struct ToolbarConfig: Codable {
    var toolbars: [Toolbar]

    struct Toolbar: Codable, Identifiable {
        var id: String { name }
        var name: String
        var buttons: [Button]
    }

    struct Button: Codable, Identifiable {
        var id: String { label }
        var icon: String            // SF Symbol name
        var label: String
        var type: ButtonType?       // "prompt" (default) or "script"
        var prompt: String?         // For type=prompt: sent to Claude
        var script: String?         // For type=script: shell command to run

        enum ButtonType: String, Codable {
            case prompt
            case script
        }

        var resolvedType: ButtonType {
            type ?? (script != nil ? .script : .prompt)
        }
    }

    static let empty = ToolbarConfig(toolbars: [])
}

/// Watches `.gosta/toolbar.json` in the working directory and publishes changes.
final class ToolbarConfigManager: ObservableObject {
    @Published var config: ToolbarConfig = .empty

    private var workingDir: String
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var dirWatcher: DispatchSourceFileSystemObject?

    var configPath: String {
        "\(workingDir)/.gosta/toolbar.json"
    }

    init(workingDir: String) {
        self.workingDir = workingDir
        loadConfig()
        watchForChanges()
    }

    func updateWorkingDir(_ dir: String) {
        stopWatching()
        workingDir = dir
        loadConfig()
        watchForChanges()
    }

    func loadConfig() {
        let path = configPath
        guard FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode(ToolbarConfig.self, from: data)
        else {
            DispatchQueue.main.async { self.config = .empty }
            return
        }
        DispatchQueue.main.async { self.config = decoded }
    }

    private func watchForChanges() {
        // Watch the .gosta directory for changes (covers file creation)
        let gostaDir = "\(workingDir)/.gosta"

        // Ensure .gosta dir exists so we can watch it
        try? FileManager.default.createDirectory(
            atPath: gostaDir,
            withIntermediateDirectories: true
        )

        // Watch directory for new files
        let dirFd = open(gostaDir, O_EVTONLY)
        if dirFd >= 0 {
            dirWatcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFd,
                eventMask: .write,
                queue: .main
            )
            dirWatcher?.setEventHandler { [weak self] in
                self?.loadConfig()
            }
            dirWatcher?.setCancelHandler { close(dirFd) }
            dirWatcher?.resume()
        }

        // Watch the config file itself if it exists
        watchConfigFile()
    }

    private func watchConfigFile() {
        let path = configPath
        guard FileManager.default.fileExists(atPath: path) else { return }

        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }

        fileWatcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        fileWatcher?.setEventHandler { [weak self] in
            // Small delay to let the write finish
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self?.loadConfig()
                // Re-watch in case file was replaced
                self?.watchConfigFile()
            }
        }
        fileWatcher?.setCancelHandler { close(fd) }
        fileWatcher?.resume()
    }

    private func stopWatching() {
        fileWatcher?.cancel()
        fileWatcher = nil
        dirWatcher?.cancel()
        dirWatcher = nil
    }

    deinit {
        stopWatching()
    }
}
