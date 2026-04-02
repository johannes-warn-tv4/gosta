import SwiftUI
import AppKit

// MARK: - File Sort

enum FileSort: String, CaseIterable, Identifiable {
    case alphabetical = "A-Z"
    case mostComments = "Comments"
    case byStatus = "Status"
    case byDirectory = "Directory"

    var id: String { rawValue }
}

// MARK: - File Filter

enum FileFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case hasComments = "Has Comments"
    case modified = "Modified"
    case added = "Added"
    case deleted = "Deleted"

    var id: String { rawValue }
}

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
        window.isMovableByWindowBackground = false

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

// MARK: - PR Comment (from GitHub)

struct PRComment: Identifiable, Decodable {
    let id: Int
    let path: String
    let line: Int?
    let originalLine: Int?
    let side: String?
    let body: String
    let user: PRUser
    let diffHunk: String?
    let htmlUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, path, line, side, body, user
        case originalLine = "original_line"
        case diffHunk = "diff_hunk"
        case htmlUrl = "html_url"
    }
}

struct PRUser: Decodable {
    let login: String
}

// MARK: - Git Status Model

final class GitStatusModel: ObservableObject {
    @Published var branch = ""
    @Published var status = ""
    @Published var fullDiff = ""
    @Published var isLoading = false
    @Published var lastError: String?

    @Published var scope: DiffScope = .working
    @Published var comments: [ReviewComment] = []
    @Published var prComments: [PRComment] = []
    @Published var prNumber: Int? = nil

    /// Parsed per-file diffs from fullDiff
    var fileDiffs: [(file: String, diff: String)] {
        guard !fullDiff.isEmpty else { return [] }
        var results: [(file: String, diff: String)] = []
        // Split on "diff --git" boundaries
        let chunks = fullDiff.components(separatedBy: "\ndiff --git ")
        for (i, chunk) in chunks.enumerated() {
            let text = i == 0 ? chunk : "diff --git " + chunk
            // Extract filename from "diff --git a/path b/path"
            let firstLine = text.prefix(while: { $0 != "\n" })
            let parts = firstLine.split(separator: " ")
            if parts.count >= 4 {
                let bPath = String(parts.last!)
                let fileName = bPath.hasPrefix("b/") ? String(bPath.dropFirst(2)) : String(bPath)
                results.append((file: fileName, diff: text))
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                results.append((file: "unknown", diff: text))
            }
        }
        return results
    }

    func refresh(workingDir: String) {
        isLoading = true
        lastError = nil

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

    func fetchPRComments(workingDir: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Detect PR number from current branch
            let prResult = self.runGitCommand("gh pr view --json number -q .number", in: workingDir)
            guard let number = Int(prResult.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                DispatchQueue.main.async {
                    self.prNumber = nil
                    self.prComments = []
                }
                return
            }

            // Fetch review comments
            let commentsResult = self.runGitCommand(
                "gh api repos/{owner}/{repo}/pulls/\(number)/comments --paginate",
                in: workingDir
            )

            DispatchQueue.main.async {
                self.prNumber = number
                guard let data = commentsResult.output.data(using: .utf8) else {
                    self.prComments = []
                    return
                }
                do {
                    self.prComments = try JSONDecoder().decode([PRComment].self, from: data)
                } catch {
                    self.prComments = []
                }
            }
        }
    }

    /// Map a PR comment to a line index within a file's diff.
    /// GitHub gives us `line` (line in the new file) or `original_line` (line in old file).
    /// We walk the diff to find which diff-output line corresponds to that file line.
    func prCommentLineIndex(for comment: PRComment, inDiff diff: String) -> Int? {
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let targetLine = comment.line ?? comment.originalLine
        guard let target = targetLine else { return nil }

        var newLineNum = 0
        var oldLineNum = 0

        for (index, line) in lines.enumerated() {
            if line.hasPrefix("@@") {
                // Parse @@ -oldStart,oldCount +newStart,newCount @@
                let parts = line.split(separator: " ")
                if parts.count >= 3 {
                    let newPart = String(parts[2]) // e.g. "+106,34"
                    let numStr = newPart.dropFirst().split(separator: ",").first ?? ""
                    newLineNum = (Int(numStr) ?? 1) - 1
                    let oldPart = String(parts[1]) // e.g. "-106,18"
                    let oldNumStr = oldPart.dropFirst().split(separator: ",").first ?? ""
                    oldLineNum = (Int(oldNumStr) ?? 1) - 1
                }
            } else if line.hasPrefix("+") && !line.hasPrefix("+++") {
                newLineNum += 1
                if comment.line != nil && newLineNum == target {
                    return index
                }
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                oldLineNum += 1
                if comment.line == nil && oldLineNum == target {
                    return index
                }
            } else if !line.hasPrefix("diff ") && !line.hasPrefix("index ") && !line.hasPrefix("---") && !line.hasPrefix("+++") {
                newLineNum += 1
                oldLineNum += 1
                if comment.line != nil && newLineNum == target {
                    return index
                }
                if comment.line == nil && oldLineNum == target {
                    return index
                }
            }
        }
        return nil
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
    @State private var scrollTarget: String? = nil
    @State private var fileSort: FileSort = .alphabetical
    @State private var fileFilter: FileFilter = .all
    @State private var collapsedGroups: Set<String> = []
    let workingDir: String
    let onPrompt: (String) -> Void

    private var parsedFiles: [(status: String, name: String)] {
        gitStatus.status
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> (status: String, name: String)? in
                let str = String(line)
                let parts = str.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return (status: String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines),
                        name: String(parts[1]))
            }
    }

    private func commentCount(for fileName: String) -> Int {
        gitStatus.comments.filter { $0.file == fileName }.count +
        gitStatus.prComments.filter { $0.path == fileName }.count
    }

    private var filteredFiles: [(status: String, name: String)] {
        switch fileFilter {
        case .all:
            return parsedFiles
        case .hasComments:
            return parsedFiles.filter { commentCount(for: $0.name) > 0 }
        case .modified:
            return parsedFiles.filter { $0.status == "M" }
        case .added:
            return parsedFiles.filter { $0.status == "A" }
        case .deleted:
            return parsedFiles.filter { $0.status == "D" }
        }
    }

    private var sortedFiles: [(status: String, name: String)] {
        let files = filteredFiles
        switch fileSort {
        case .alphabetical:
            return files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .mostComments:
            return files.sorted { commentCount(for: $0.name) > commentCount(for: $1.name) }
        case .byStatus:
            let order: [String: Int] = ["A": 0, "M": 1, "R": 2, "D": 3]
            return files.sorted { (order[$0.status] ?? 9) < (order[$1.status] ?? 9) }
        case .byDirectory:
            return files.sorted {
                let dir0 = ($0.name as NSString).deletingLastPathComponent
                let dir1 = ($1.name as NSString).deletingLastPathComponent
                if dir0 == dir1 {
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                return dir0.localizedStandardCompare(dir1) == .orderedAscending
            }
        }
    }

    private var sortedFileDiffs: [(file: String, diff: String)] {
        let order = sortedFiles.map(\.name)
        return gitStatus.fileDiffs.sorted { a, b in
            let ia = order.firstIndex(of: a.file) ?? Int.max
            let ib = order.firstIndex(of: b.file) ?? Int.max
            return ia < ib
        }
    }

    /// Groups for the sidebar — nil means flat list (no grouping)
    private var groupedFiles: [(group: String, files: [(status: String, name: String)])]? {
        let files = sortedFiles
        switch fileSort {
        case .byDirectory:
            let grouped = Dictionary(grouping: files) {
                ($0.name as NSString).deletingLastPathComponent
            }
            return grouped.keys.sorted().map { dir in
                (group: dir.isEmpty ? "/" : dir, files: grouped[dir]!)
            }
        case .byStatus:
            let labels: [String: String] = ["A": "Added", "M": "Modified", "R": "Renamed", "D": "Deleted"]
            let order: [String] = ["A", "M", "R", "D"]
            let grouped = Dictionary(grouping: files, by: \.status)
            return order.compactMap { status in
                guard let files = grouped[status], !files.isEmpty else { return nil }
                return (group: labels[status] ?? status, files: files)
            }
        default:
            return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Label(gitStatus.branch.isEmpty ? "Review" : gitStatus.branch, systemImage: "arrow.triangle.branch")
                        .font(.system(.body, design: .monospaced))
                        .fontWeight(.semibold)
                    if let pr = gitStatus.prNumber {
                        Text("#\(pr)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.1))
                            .cornerRadius(4)
                    }
                }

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

                Button(action: {
                    gitStatus.refresh(workingDir: workingDir)
                    gitStatus.fetchPRComments(workingDir: workingDir)
                }) {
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
                HSplitView {
                    // File list
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Picker("Sort", selection: $fileSort) {
                                ForEach(FileSort.allCases) { sort in
                                    Text(sort.rawValue).tag(sort)
                                }
                            }
                            .pickerStyle(.menu)
                            .font(.caption)

                            Picker("Filter", selection: $fileFilter) {
                                ForEach(FileFilter.allCases) { filter in
                                    Text(filter.rawValue).tag(filter)
                                }
                            }
                            .pickerStyle(.menu)
                            .font(.caption)

                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                if let groups = groupedFiles {
                                    ForEach(groups, id: \.group) { group in
                                        let isCollapsed = collapsedGroups.contains(group.group)

                                        // Group header
                                        HStack(spacing: 4) {
                                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                                .font(.system(size: 8))
                                            Text(group.group)
                                            Spacer()
                                            Text("\(group.files.count)")
                                                .foregroundStyle(.tertiary)
                                        }
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .padding(.vertical, 4)
                                        .padding(.horizontal, 4)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if isCollapsed {
                                                collapsedGroups.remove(group.group)
                                            } else {
                                                collapsedGroups.insert(group.group)
                                            }
                                        }
                                        .padding(.top, group.group == groups.first?.group ? 0 : 8)

                                        if !isCollapsed {
                                            ForEach(group.files, id: \.name) { file in
                                                fileRow(file)
                                            }
                                        }
                                    }
                                } else {
                                    ForEach(sortedFiles, id: \.name) { file in
                                        fileRow(file)
                                    }
                                }
                            }
                            .padding(8)
                        }
                    }
                    .frame(minWidth: 140, idealWidth: 220, maxWidth: 400)

                    // All diffs in one scroll view
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                ForEach(sortedFileDiffs, id: \.file) { fileDiff in
                                    Section {
                                        DiffView(
                                            diff: fileDiff.diff,
                                            fileName: fileDiff.file,
                                            model: gitStatus
                                        )

                                        Divider()
                                            .padding(.vertical, 4)
                                    } header: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "doc.text")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Text(fileDiff.file)
                                                .font(.system(.caption, design: .monospaced))
                                                .fontWeight(.semibold)
                                            Spacer()
                                            Button(action: {
                                                let fullPath = (workingDir as NSString).appendingPathComponent(fileDiff.file)
                                                NSWorkspace.shared.open(URL(fileURLWithPath: fullPath))
                                            }) {
                                                Image(systemName: "arrow.up.forward.app")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                            .help("Open in editor")
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .background(Color(.controlBackgroundColor))
                                        .id(fileDiff.file)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: scrollTarget) {
                            if let target = scrollTarget {
                                withAnimation {
                                    proxy.scrollTo(target, anchor: .top)
                                }
                                scrollTarget = nil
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
            gitStatus.fetchPRComments(workingDir: workingDir)
        }
    }

    @ViewBuilder
    private func fileRow(_ file: (status: String, name: String)) -> some View {
        let localCount = gitStatus.comments.filter { $0.file == file.name }.count
        let prCount = gitStatus.prComments.filter { $0.path == file.name }.count
        FileStatusRow(status: file.status, name: file.name,
                      localCommentCount: localCount,
                      prCommentCount: prCount)
            .contentShape(Rectangle())
            .onTapGesture {
                scrollTarget = file.name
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

    private func prCommentsForLine(_ index: Int) -> [PRComment] {
        model.prComments.filter { comment in
            comment.path == fileName &&
            model.prCommentLineIndex(for: comment, inDiff: diff) == index
        }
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

                // PR comments from GitHub
                ForEach(prCommentsForLine(index)) { prComment in
                    PRCommentView(comment: prComment)
                }

                // Local review comments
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
        .frame(maxWidth: 400, alignment: .leading)
    }
}

struct PRCommentView: View {
    let comment: PRComment

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "bubble.left.fill")
                .font(.caption2)
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text(comment.user.login)
                    .font(.system(.caption2, design: .default))
                    .fontWeight(.semibold)
                    .foregroundStyle(.purple)
                Text(comment.body)
                    .font(.system(.caption, design: .default))
            }
            Spacer()
            if let urlStr = comment.htmlUrl, let url = URL(string: urlStr) {
                Button(action: { NSWorkspace.shared.open(url) }) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                }
                .buttonStyle(.plain)
                .help("Open in GitHub")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.purple.opacity(0.08))
        .cornerRadius(4)
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .frame(maxWidth: 400, alignment: .leading)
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
        .frame(maxWidth: 400, alignment: .leading)
        .onAppear { isFocused = true }
    }
}

struct FileStatusRow: View {
    let status: String
    let name: String
    var localCommentCount: Int = 0
    var prCommentCount: Int = 0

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

            VStack(alignment: .leading, spacing: 1) {
                Text((name as NSString).lastPathComponent)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                let dir = (name as NSString).deletingLastPathComponent
                if !dir.isEmpty {
                    Text(dir)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            if prCommentCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 8))
                    Text("\(prCommentCount)")
                        .font(.system(.caption2, design: .default))
                }
                .foregroundStyle(.purple)
            }
            if localCommentCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 8))
                    Text("\(localCommentCount)")
                        .font(.system(.caption2, design: .default))
                }
                .foregroundStyle(.blue)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .cornerRadius(4)
    }
}