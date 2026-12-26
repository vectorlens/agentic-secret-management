import AppKit
import Shared

struct Settings: Codable {
    /// The 1Password account's name or ID.
    var account: String?

    static func load() -> Settings {
        FileManager.default.contents(atPath: Folder.standard.settings).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    func save() throws { try JSONEncoder().encode(self).write(to: URL(fileURLWithPath: Folder.standard.settings), options: .atomic) }
}

/// Nil when the person closes the window without an answer.
func askForAccount(current: String?) -> String? {
    let alert = NSAlert()
    alert.messageText = t("Which 1Password account should agents use?")
    alert.informativeText = t("Type its name as shown at the top of the sidebar in 1Password. In 1Password, turn on Settings > Developer > Integrate with 1Password SDKs.")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = current ?? ""
    alert.accessoryView = field
    alert.addButton(withTitle: t("Save"))
    alert.addButton(withTitle: t("Cancel"))
    alert.window.initialFirstResponder = field
    NSApp.activate()
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
}
