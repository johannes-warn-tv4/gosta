import SwiftUI
import AppKit

// MARK: - Diff Scope

enum DiffScope: String, CaseIterable, Identifiable {
    case working = "Working Changes"
    case staged = "Staged"
    case branch = "Branch vs main"

    var id: String { rawValue }
}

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
        window.title = "Code Review"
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

// MARK: - Review Comment

struct ReviewComment: Identifiable {
    let id = UUID()
    let file: String
    let lineIndex: Int       // index in the diff output
    let contextLines: String // surrounding diff lines for context
    var text: String
}

// MARK: - Git Status Model

final class GitStatusModel: ObservableObject {
    @Published var branch = ""
    @Published var status = ""
    @Published var fullDiff = ""
    @Published var isLoading = false
    @Published var lastError: String?

    @Published var selectedFile: String?
    @Published var selectedDiff: String?
    @Published var isDiffLoading = false

    @Published var scope: DiffScope = .working
    @Published var comments: [ReviewComment] = []

    func refresh(workingDir: String) {
        isLoading = true
        lastError = nil
        selectedFile = nil
        selectedDiff = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let branchResult = self.runGitCommand("git branch --show-current", in: workingDir)

            let statusResult: (output: String, error: String?)
            let diffResult: (output: String, error: String?)

            switch self.scope {
            case .working:
                statusResult = self.runGitCommand("git diff --name-status", in: workingDir)
                diffResult = self.runGitCommand("git diff", in: workingDir)
            case .staged:
                statusResult = self.runGitCommand("git diff --cached --name-status", in: workingDir)
                diffResult = self.runGitCommand("git diff --cached", in: workingDir)
            case .branch:
                // Find the merge base with main
                let base = self.runGitCommand("git merge-base main HEAD", in: workingDir)
                let baseRef = base.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if baseRef.isEmpty {
                    statusResult = (output: "", error: base.error ?? "Could not find merge base with main")
                    diffResult = (output: "", error: nil)
                } else {
                    statusResult = self.runGitCommand("git diff --name-status \(baseRef)...HEAD", in: workingDir)
                    diffResult = self.runGitCommand("git diff \(baseRef)...HEAD", in: workingDir)
                }
            }

            DispatchQueue.main.async {
                if let error = statusResult.error {
                    self.lastError = error
                    self.status = ""
                    self.fullDiff = ""
                    self.branch = ""
                } else {
                    self.status = statusResult.output
                    self.fullDiff = diffResult.output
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
            let result: (output: String, error: String?)

            switch self.scope {
            case .working:
                let diff = self.runGitCommand("git diff -- \(self.shellEscape(file))", in: workingDir)
                if diff.output.isEmpty {
                    // Untracked or new — show file contents
                    let contents = self.runGitCommand("cat \(self.shellEscape(file))", in: workingDir)
                    result = (output: "(new file)\n\n" + contents.output, error: nil)
                } else {
                    result = diff
                }
            case .staged:
                result = self.runGitCommand("git diff --cached -- \(self.shellEscape(file))", in: workingDir)
            case .branch:
                let base = self.runGitCommand("git merge-base main HEAD", in: workingDir)
                let baseRef = base.output.trimmingCharacters(in: .whitespacesAndNewlines)
                result = self.runGitCommand("git diff \(baseRef)...HEAD -- \(self.shellEscape(file))", in: workingDir)
            }

            DispatchQueue.main.async {
                self.selectedDiff = result.output
                self.isDiffLoading = false
            }
        }
    }

    private func shellEscape(_ str: String) -> String {
        "'" + str.replacingOccurrences(of: "'", with: "'\\''") + "'"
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

    private var parsedFiles: [(status: String, name: String)] {
        gitStatus.status
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> (status: String, name: String)? in
                let str = String(line)
                // --name-status format: "M\tfile.swift" or "A\tfile.swift"
                let parts = str.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return (status: String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines),
                        name: String(parts[1]))
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label(gitStatus.branch.isEmpty ? "Review" : gitStatus.branch, systemImage: "arrow.triangle.branch")
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.semibold)

                Spacer()

                Picker("", selection: $gitStatus.scope) {
                    ForEach(DiffScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
                .onChange(of: gitStatus.scope) {
                    gitStatus.refresh(workingDir: workingDir)
                }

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
            } else if parsedFiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.title)
                        .foregroundStyle(.green)
                    Text("No changes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    // File list
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(parsedFiles, id: \.name) { file in
                                FileStatusRow(status: file.status, name: file.name,
                                              isSelected: gitStatus.selectedFile == file.name)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        gitStatus.loadDiff(for: file.name, workingDir: workingDir)
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .frame(width: 220)

                    Divider()

                    // Diff view
                    Group {
                        if gitStatus.isDiffLoading {
                            VStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        } else if let diff = gitStatus.selectedDiff,
                                  let file = gitStatus.selectedFile {
                            ScrollView([.horizontal, .vertical]) {
                                DiffView(
                                    diff: diff,
                                    fileName: file,
                                    model: gitStatus
                                )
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

            // Bottom bar
            HStack(spacing: 12) {
                let commentCount = gitStatus.comments.count

                Button(action: {
                    let grouped = Dictionary(grouping: gitStatus.comments, by: \.file)
                    var prompt = "I've reviewed the code changes and have the following comments. " +
                        "Please address each one:\n\n"
                    for (file, fileComments) in grouped {
                        prompt += "## \(file)\n\n"
                        for comment in fileComments {
                            prompt += "Context:\n```\n\(comment.contextLines)\n```\n"
                            prompt += "Comment: \(comment.text)\n\n"
                        }
                    }
                    onPrompt(prompt)
                    gitStatus.comments.removeAll()
                }) {
                    Label("Submit \(commentCount) Comment\(commentCount == 1 ? "" : "s")",
                          systemImage: "paperplane")
                }
                .disabled(commentCount == 0)

                if commentCount > 0 {
                    Button(action: {
                        gitStatus.comments.removeAll()
                    }) {
                        Label("Clear", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                let fileCount = parsedFiles.count
                Text("\(fileCount) file\(fileCount == 1 ? "" : "s") changed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color(.controlBackgroundColor))
        }
        .frame(minWidth: 500, minHeight: 300)
        .onAppear {
            gitStatus.refresh(workingDir: workingDir)
        }
    }
}

struct DiffView: View {
    let diff: String
    let fileName: String
    @ObservedObject var model: GitStatusModel

    @State private var commentingAtLine: Int? = nil
    @State private var commentText = ""

    private var lines: [String] {
        diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func contextLines(around index: Int) -> String {
        let start = max(0, index - 3)
        let end = min(lines.count - 1, index + 3)
        return lines[start...end].joined(separator: "\n")
    }

    private func commentsForLine(_ index: Int) -> [ReviewComment] {
        model.comments.filter { $0.file == fileName && $0.lineIndex == index }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                // The diff line
                Text(line)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(colorForLine(line))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(backgroundForLine(line))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if commentingAtLine == index {
                            commentingAtLine = nil
                        } else {
                            commentingAtLine = index
                            commentText = ""
                        }
                    }

                // Existing comments on this line
                ForEach(commentsForLine(index)) { comment in
                    InlineCommentView(text: comment.text, onRemove: {
                        model.comments.removeAll { $0.id == comment.id }
                    })
                }

                // Comment input field
                if commentingAtLine == index {
                    CommentInputView(text: $commentText, onSubmit: {
                        guard !commentText.isEmpty else { return }
                        let comment = ReviewComment(
                            file: fileName,
                            lineIndex: index,
                            contextLines: contextLines(around: index),
                            text: commentText
                        )
                        model.comments.append(comment)
                        commentText = ""
                        commentingAtLine = nil
                    }, onCancel: {
                        commentText = ""
                        commentingAtLine = nil
                    })
                }
            }
        }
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

// MARK: - Inline Comment Views

struct InlineCommentView: View {
    let text: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "bubble.left.fill")
                .font(.caption2)
                .foregroundStyle(.blue)
            Text(text)
                .font(.system(.caption, design: .default))
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08))
        .cornerRadius(4)
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
    }
}

struct CommentInputView: View {
    @Binding var text: String
    let onSubmit: () -> Void
    let onCancel: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Leave a comment...", text: $text, axis: .vertical)
                .font(.system(.caption, design: .default))
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit(onSubmit)

            Button(action: onSubmit) {
                Image(systemName: "arrow.up.circle.fill")
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)

            Button(action: onCancel) {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.blue.opacity(0.05))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.blue.opacity(0.3), lineWidth: 1)
        )
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .onAppear { isFocused = true }
    }
}

struct FileStatusRow: View {
    let status: String
    let name: String
    let isSelected: Bool

    private var statusIcon: String {
        switch status {
        case "M": return "pencil.circle"
        case "A": return "plus.circle.fill"
        case "D": return "minus.circle"
        case "R": return "arrow.right.circle"
        default: return "circle"
        }
    }

    private var statusColor: Color {
        switch status {
        case "M": return .orange
        case "A": return .green
        case "D": return .red
        case "R": return .blue
        default: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .frame(width: 16)

            Text(name)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
        .cornerRadius(4)
    }
}