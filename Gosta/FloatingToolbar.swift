import SwiftUI
import AppKit

/// Manages the floating toolbar panel.
final class FloatingToolbarController: ObservableObject {
    private var panel: NSPanel?
    private var configManager: ToolbarConfigManager
    private var onPrompt: (String) -> Void
    private var workingDir: String

    @Published var isVisible = false

    init(configManager: ToolbarConfigManager, workingDir: String, onPrompt: @escaping (String) -> Void) {
        self.configManager = configManager
        self.workingDir = workingDir
        self.onPrompt = onPrompt
    }

    func toggle() {
        if let panel, panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if panel == nil {
            createPanel()
        }
        panel?.orderFront(nil)
        isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    private func createPanel() {
        let content = FloatingToolbarView(
            configManager: configManager,
            workingDir: workingDir,
            onPrompt: onPrompt
        )

        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = NSRect(x: 0, y: 0, width: 220, height: 300)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 300),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Toolbar"
        panel.contentView = hostingView
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.maxX - 240
            let y = screen.visibleFrame.maxY - 320
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        self.panel = panel
    }
}

// MARK: - Script runner

final class ScriptRunner: ObservableObject {
    struct Result: Identifiable {
        let id = UUID()
        let buttonLabel: String
        let output: String
        let exitCode: Int32
        let isRunning: Bool
    }

    @Published var lastResult: Result?

    func run(script: String, workingDir: String, label: String) {
        DispatchQueue.main.async {
            self.lastResult = Result(buttonLabel: label, output: "Running...", exitCode: 0, isRunning: true)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let pipe = Pipe()

            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", script]
            process.currentDirectoryURL = URL(fileURLWithPath: workingDir)
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? "(no output)"

                DispatchQueue.main.async {
                    self.lastResult = Result(
                        buttonLabel: label,
                        output: output,
                        exitCode: process.terminationStatus,
                        isRunning: false
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastResult = Result(
                        buttonLabel: label,
                        output: "Failed to run: \(error.localizedDescription)",
                        exitCode: -1,
                        isRunning: false
                    )
                }
            }
        }
    }
}

// MARK: - View

struct FloatingToolbarView: View {
    @ObservedObject var configManager: ToolbarConfigManager
    @StateObject private var scriptRunner = ScriptRunner()
    let workingDir: String
    let onPrompt: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if configManager.config.toolbars.isEmpty {
                emptyState
            } else {
                toolbarList
            }

            // Script output area
            if let result = scriptRunner.lastResult {
                Divider()
                scriptOutputView(result)
            }
        }
        .frame(minWidth: 200, maxWidth: 320)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "hammer.circle")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("No toolbar configured")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Ask Claude to add buttons!\ne.g. \"add a build button\nto the toolbar\"")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
    }

    private var toolbarList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(configManager.config.toolbars) { toolbar in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(toolbar.name)
                            .font(.system(.caption, design: .monospaced))
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)

                        ForEach(toolbar.buttons) { button in
                            toolbarButton(button)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func toolbarButton(_ button: ToolbarConfig.Button) -> some View {
        let isScript = button.resolvedType == .script

        return Button(action: { tapped(button) }) {
            HStack(spacing: 8) {
                Image(systemName: button.icon)
                    .frame(width: 18)
                    .foregroundStyle(isScript ? .green : .blue)
                Text(button.label)
                    .font(.system(.body, design: .monospaced))
                Spacer()
                if isScript {
                    Image(systemName: "terminal")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(.controlBackgroundColor))
        )
    }

    private func tapped(_ button: ToolbarConfig.Button) {
        switch button.resolvedType {
        case .script:
            if let script = button.script {
                scriptRunner.run(script: script, workingDir: workingDir, label: button.label)
            }
        case .prompt:
            if let prompt = button.prompt {
                onPrompt(prompt)
            }
        }
    }

    private func scriptOutputView(_ result: ScriptRunner.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if result.isRunning {
                    ProgressView()
                        .scaleEffect(0.6)
                }
                Text(result.buttonLabel)
                    .font(.system(.caption, design: .monospaced))
                    .fontWeight(.semibold)
                Spacer()
                if !result.isRunning {
                    Text(result.exitCode == 0 ? "OK" : "Exit \(result.exitCode)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(result.exitCode == 0 ? .green : .red)
                }
                Button(action: { scriptRunner.lastResult = nil }) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            ScrollView {
                Text(result.output)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
        }
        .padding(10)
        .background(Color(.controlBackgroundColor))
    }
}
