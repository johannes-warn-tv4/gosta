import SwiftUI
import AppKit

struct FolderPickerView: View {
    let onSelect: (String) -> Void
    @State private var recentFolders: [String] = FolderPickerView.loadRecents()

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)

            Text("Gösta")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("Pick a project folder to get started")
                .font(.title3)
                .foregroundStyle(.secondary)

            Button(action: pickFolder) {
                Label("Open Folder...", systemImage: "folder")
                    .font(.title3)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            if !recentFolders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)

                    ForEach(recentFolders, id: \.self) { folder in
                        Button(action: { selectFolder(folder) }) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.blue)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(URL(fileURLWithPath: folder).lastPathComponent)
                                        .fontWeight(.medium)
                                    Text(folder)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(.controlBackgroundColor))
                        )
                    }
                }
                .frame(maxWidth: 400)
            }

            Spacer()
        }
        .padding(40)
        .background(Color(.windowBackgroundColor))
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a project folder for Gösta"
        panel.prompt = "Open"

        if panel.runModal() == .OK, let url = panel.url {
            selectFolder(url.path)
        }
    }

    private func selectFolder(_ path: String) {
        FolderPickerView.saveRecent(path)
        onSelect(path)
    }

    // MARK: - Recents persistence

    private static let recentsKey = "com.gosta.recentFolders"
    private static let maxRecents = 5

    static func loadRecents() -> [String] {
        UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }

    static func saveRecent(_ path: String) {
        var recents = loadRecents()
        recents.removeAll { $0 == path }
        recents.insert(path, at: 0)
        if recents.count > maxRecents {
            recents = Array(recents.prefix(maxRecents))
        }
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }
}
