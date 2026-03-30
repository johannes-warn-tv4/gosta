import Foundation

struct ChatMessage: Identifiable {
    let id = UUID()
    var role: Role
    var content: String
    var toolName: String?

    enum Role {
        case user
        case assistant
        case tool
    }
}
