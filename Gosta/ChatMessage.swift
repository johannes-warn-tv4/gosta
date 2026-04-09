import Foundation

struct ChatMessage: Identifiable {
    let id = UUID()
    var role: Role
    var content: String
    var toolName: String?
    var toolInput: String?
    var isCollapsed: Bool = false
    var imagePath: String?

    enum Role {
        case user
        case assistant
        case tool       // tool invocation (e.g. "Bash: ls -la")
        case toolResult // tool output
        case system     // system/init messages
    }
}
