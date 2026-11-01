import AppIntents

// The Action button (Settings → Action Button → Shortcut → "Record a note") and Siri on the watch.
struct RecordNoteIntent: AppIntent {
  static let title: LocalizedStringResource = "Record a note"
  static let description = IntentDescription("Opens the app and starts recording a voice note for the inbox.")
  static let openAppWhenRun = true
  @MainActor
  func perform() async throws -> some IntentResult {
    Store.shared.recordNow = true
    return .result()
  }
}

// "Note in Gubernos": Siri asks for the text (dictated on the watch) and it goes to the inbox as a note.
struct AddNoteIntent: AppIntent {
  static let title: LocalizedStringResource = "Add a note"
  static let description = IntentDescription("A spoken note for the inbox.")
  static let openAppWhenRun = false
  @Parameter(title: "Note", requestValueDialog: "What's the note?") var text: String
  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return .result(dialog: "Nothing to add.") }
    Store.shared.noteText(t)
    return .result(dialog: "Noted.")
  }
}

struct WatchShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: RecordNoteIntent(), phrases: ["Record a note in \(.applicationName)", "Запиши заметку в \(.applicationName)"],
                shortTitle: "Record a note", systemImageName: "mic.fill")
    AppShortcut(intent: AddNoteIntent(), phrases: ["Note in \(.applicationName)", "Заметка в \(.applicationName)"],
                shortTitle: "Add a note", systemImageName: "square.and.pencil")
  }
}
