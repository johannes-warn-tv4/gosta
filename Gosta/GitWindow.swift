import SwiftUI
import AppKit

/// Manages the git window.
final class GitWindowController: ObservableObject {
    private var window: NSWindow?
    private var workingDir: String
    private var onPrompt: (String) -> Void

    @Published var isVisible = false

    init(workingDir: String, onPrompt: @escaping (String) -> Void) {
        self.workingDir = workingDir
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

    func updateWorkingDir(_ newDir: String) {
        self.workingDir = newDir
        if let window {
            let content = GitWindowView(
                workingDir: workingDir,
                onPrompt: onPrompt
            )
            let hostingView = NSHostingView(rootView: content)
            hostingView.frame = window.contentView?.frame ?? NSRect(x: 0, y: 0, width: 300, height: 400)
            window.contentView = hostingView
        }
    }

    private func createWindow() {
        let content = GitWindowView(
            workingDir: workingDir,
            onPrompt: onPrompt
        )

        let hostingView = NSHostingView(rootView: content)
        hostingView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Git"
        window.contentView = hostingView
        window.isMovableByWindowBackground = true

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.minX + 20
            let y = screen.visibleFrame.maxY - 420
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        self.window = window
    }
}

// MARK: - Git Status Model

final class GitStatusModel: ObservableObject {
    @Published var branch = ""
    @Published var status = ""
    @Published var isLoading = false
    @Published var lastError: String?

    @Published var selectedFile: String?
    @Published var selectedDiff: String?
    @Published var isDiffLoading = false

    func refresh(workingDir: String) {
        isLoading = true
        lastError = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let statusResult = self.runGitCommand("git status --porcelain", in: workingDir)
            let branchResult = self.runGitCommand("git branch --show-current", in: workingDir)

            DispatchQueue.main.async {
                if let error = statusResult.error {
                    self.lastError = error
                    self.status = ""
                    self.branch = ""
                } else {
                    self.status = statusResult.output
                    self.branch = branchResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                self.isLoading = false
            }
        }
    }

    func loadDiff(for file: String, workingDir: String) {
        selectedFile = file
        isDiffLoading = true

        DispatchQueue.global(qos: .userInitiated).async {
            // Try tracked diff first, fall back to showing new file contents
            var result = self.runGitCommand("git diff -- \(file)", in: workingDir)
            if result.output.isEmpty {
                // Might be staged or untracked
                let staged = self.runGitCommand("git diff --cached -- \(file)", in: workingDir)
                if !staged.output.isEmpty {
                    result = staged
                } else {
                    // Untracked file — show contents
                    let contents = self.runGitCommand("cat \(file)", in: workingDir)
                    result = (output: "(new file)\n\n" + contents.output, error: nil)
                }
            }

            DispatchQueue.main.async {
                self.selectedDiff = result.output
                self.isDiffLoading = false
            }
        }
    }

    private func runGitCommand(_ command: String, in workingDir: String) -> (output: String, error: String?) {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: workingDir)
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        do {
            try process.run()
            process.waitUntilExit()

            let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: outputData, encoding: .utf8) ?? ""

            if process.terminationStatus != 0 {
                let error = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                return (output, error)
            }

            return (output, nil)
        } catch {
            return ("", error.localizedDescription)
        }
    }
}

// MARK: - View

struct GitWindowView: View {
    @StateObject private var gitStatus = GitStatusModel()
    let workingDir: String
    let onPrompt: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label(gitStatus.branch.isEmpty ? "Git" : gitStatus.branch, systemImage: "arrow.triangle.branch")
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.semibold)

                Spacer()

                Button(action: { gitStatus.refresh(workingDir: workingDir) }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .disabled(gitStatus.isLoading)
            }
            .padding(12)
            .background(Color(.controlBackgroundColor))

            Divider()

            // Content
            if gitStatus.isLoading {
                Spacer()
                ProgressView("Loading...")
                    .font(.caption)
                Spacer()
            } else if let error = gitStatus.lastError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text("Git Error")
                        .font(.caption)
                        .fontWeight(.medium)
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if gitStatus.status.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.title)
                        .foregroundStyle(.green)
                    Text("Working tree clean")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    // File list
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(gitStatus.status.split(separator: "\n"), id: \.self) { line in
                                let lineStr = String(line)
                                let fileName = lineStr.count > 3 ? String(lineStr.dropFirst(3)) : lineStr
                                GitStatusLineView(line: lineStr)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .background(
                                        gitStatus.selectedFile == fileName
                                            ? Color.accentColor.opacity(0.2)
                                            : Color.clear
                                    )
                                    .cornerRadius(4)
                                    .onTapGesture {
                                        gitStatus.loadDiff(for: fileName, workingDir: workingDir)
                                    }
                            }
                        }
                        .padding(12)
                    }
                    .frame(width: 200)

                    Divider()

                    // Diff view
                    Group {
                        if gitStatus.isDiffLoading {
                            VStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        } else if let diff = gitStatus.selectedDiff {
                            ScrollView([.horizontal, .vertical]) {
                                DiffView(diff: diff)
                                    .padding(8)
                            }
                        } else {
                            VStack {
                                Spacer()
                                Text("Select a file to view changes")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider()

            // Actions
            HStack(spacing: 8) {
                gitActionButton("Stage All", icon: "plus.circle") {
                    onPrompt("git add -A")
                }

                gitActionButton("Commit", icon: "checkmark.circle") {
                    onPrompt("Create a git commit with the staged changes")
                }

                gitActionButton("Push", icon: "arrow.up.circle") {
                    onPrompt("git push")
                }

                Spacer()

                gitActionButton("Pull", icon: "arrow.down.circle") {
                    onPrompt("git pull")
                }
            }
            .padding(10)
            .background(Color(.controlBackgroundColor))
        }
        .frame(minWidth: 500, minHeight: 300)
        .onAppear {
            gitStatus.refresh(workingDir: workingDir)
        }
    }

    private func gitActionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.caption2)
            }
            .frame(width: 50)
        }
        .buttonStyle(.plain)
    }
}

struct DiffView: View {
    let diff: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                let lineStr = String(line)
                Text(lineStr)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(colorForLine(lineStr))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(backgroundForLine(lineStr))
            }
        }
        .textSelection(.enabled)
    }

    private func colorForLine(_ line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return .secondary
        } else if line.hasPrefix("+") {
            return Color(.labelColor)
        } else if line.hasPrefix("-") {
            return Color(.labelColor)
        } else if line.hasPrefix("@@") {
            return .blue
        } else if line.hasPrefix("diff ") {
            return .secondary
        }
        return .primary
    }

    private func backgroundForLine(_ line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return .clear
        } else if line.hasPrefix("+") {
            return .green.opacity(0.15)
        } else if line.hasPrefix("-") {
            return .red.opacity(0.15)
        } else if line.hasPrefix("@@") {
            return .blue.opacity(0.08)
        }
        return .clear
    }
}

struct GitStatusLineView: View {
    let line: String

    var statusIcon: String {
        guard line.count > 1 else { return "questionmark" }
        let status = line.prefix(2)

        switch status {
        case "??": return "plus.circle"
        case " M", "M ": return "pencil.circle"
        case "MM": return "pencil.circle.fill"
        case " D", "D ": return "minus.circle"
        case " A", "A ": return "plus.circle.fill"
        case "R ": return "arrow.right.circle"
        default: return "circle"
        }
    }

    var statusColor: Color {
        guard line.count > 1 else { return .secondary }
        let status = line.prefix(2)

        switch status {
        case "??": return .gray
        case " M", "M ", "MM": return .orange
        case " D", "D ": return .red
        case " A", "A ": return .green
        case "R ": return .blue
        default: return .secondary
        }
    }

    var fileName: String {
        guard line.count > 3 else { return line }
        return String(line.dropFirst(3))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .frame(width: 20)

            Text(fileName)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
        .padding(.vertical, 2)
    }
}