import SwiftUI
import AppKit

struct MessageView: View {
    let message: ChatMessage

    @State private var isExpanded: Bool = false

    var body: some View {
        switch message.role {
        case .user:
            userBubble
        case .assistant:
            assistantBubble
        case .tool:
            toolCallRow
        case .toolResult:
            toolResultRow
        case .system:
            systemRow
        }
    }

    // MARK: - User message

    private var userBubble: some View {
        HStack {
            Spacer()
            Text(message.content)
                .font(.system(.body, design: .monospaced))
                .padding(12)
                .background(Color.blue.opacity(0.15))
                .cornerRadius(12)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    // MARK: - Assistant message

    private var assistantBubble: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(.orange)
                .frame(width: 24, height: 24)
                .overlay(
                    Image(systemName: "sparkle")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                )

            Text(message.content)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .lineSpacing(4)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    // MARK: - Tool call (compact row)

    private var toolCallRow: some View {
        HStack(spacing: 6) {
            Image(systemName: iconForTool(message.toolName ?? ""))
                .font(.system(size: 11))
                .foregroundStyle(.purple)
                .frame(width: 16)

            Text(message.toolName ?? "Tool")
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.semibold)
                .foregroundStyle(.purple)

            Text(message.content)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 2)
    }

    // MARK: - Tool result (collapsible)

    private var toolResultRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let path = message.imagePath,
               let nsImage = NSImage(contentsOfFile: path) {
                // Screenshot preview
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 200)
                    .cornerRadius(6)
                    .onTapGesture {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    }
                    .help("Click to open in Preview")
            } else {
                Button(action: { withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() } }) {
                    HStack(spacing: 4) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9))
                        Text("Output")
                            .font(.system(.caption, design: .monospaced))
                        Text("(\(message.content.count) chars)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Text(message.content)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.controlBackgroundColor))
                        .cornerRadius(6)
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 2)
        .onAppear {
            // Auto-expand short results
            isExpanded = !message.isCollapsed
        }
    }

    // MARK: - System message

    private var systemRow: some View {
        HStack {
            Image(systemName: "info.circle")
                .font(.caption2)
            Text(message.content)
                .font(.system(.caption2, design: .monospaced))
        }
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
    }

    // MARK: - Helpers

    private func iconForTool(_ name: String) -> String {
        switch name {
        case "Bash": return "terminal"
        case "Read": return "doc.text"
        case "Write": return "doc.badge.plus"
        case "Edit", "MultiEdit": return "pencil"
        case "Glob": return "doc.text.magnifyingglass"
        case "Grep": return "magnifyingglass"
        case "WebSearch": return "globe"
        case "WebFetch": return "arrow.down.doc"
        default: return "wrench"
        }
    }
}
