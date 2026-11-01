import AppIntents
import Foundation

// "Add to Gubernos": Siri ("Add to Gubernos", "Добавь в Gubernos"), the Shortcuts app, the Action button, Back Tap. Runs without opening
// the app: the text goes through the quick-add parser and becomes a task in the vault (Gubernos/QuickCapture.swift); a time
// sets a reminder that rings from the phone.
struct AddTaskIntent: AppIntent {
  static let title: LocalizedStringResource = "Add task"
  static let description = IntentDescription("Add a task. Dates, times, #project, p1 and @agent work like the app's quick add: \"call the doctor tomorrow 10:00\".")
  static let openAppWhenRun = false

  @Parameter(title: "Task", requestValueDialog: "What should I add?")
  var text: String

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let store = VaultStore()
    guard let vault = store.folder else { return .result(dialog: "Open \(Brand.name) once and choose your system folder first.") }
    let added = try QuickCapture.add(text, vault: vault, data: store.dataDir)
    if let at = added.reminder { await Reminders.shared.addOne(id: added.id, title: added.title, at: at, due: added.due) }
    let parts = [added.due.map { "📅 \($0)" }, added.reminder.map { "⏰ \($0.suffix(5))" }, added.project.map { "#\($0)" }].compactMap { $0 }
    return .result(dialog: "Added: \(added.title)\(parts.isEmpty ? "" : " · " + parts.joined(separator: " · "))")
  }
}

// Opens the app straight into quick add (the widget and the Control Center / lock-screen button use the gubernos://add link).
struct OpenQuickAddIntent: AppIntent {
  static let title: LocalizedStringResource = "Open quick add"
  static let openAppWhenRun = true
  @MainActor
  func perform() async throws -> some IntentResult {
    Reminders.shared.openHash?("#/add") ?? { Reminders.shared.queueHash("#/add") }()
    return .result()
  }
}

struct GubernosShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: AddTaskIntent(), phrases: ["Add to \(.applicationName)", "Add a task to \(.applicationName)", "Добавь в \(.applicationName)", "Новая задача в \(.applicationName)"],
                shortTitle: "Add task", systemImageName: "plus.circle")
    AppShortcut(intent: OpenQuickAddIntent(), phrases: ["Open \(.applicationName) quick add"], shortTitle: "Quick add", systemImageName: "square.and.pencil")
    AppShortcut(intent: LogHabitIntent(), phrases: ["Log a habit in \(.applicationName)", "Log \(\.$habit) in \(.applicationName)", "Отметь привычку в \(.applicationName)"],
                shortTitle: "Log a habit", systemImageName: "checkmark.circle")
    AppShortcut(intent: OpenProtocolIntent(), phrases: ["Open \(.applicationName) protocol"], shortTitle: "Protocol", systemImageName: "sunrise")
  }
}

// "Log a habit": the Shortcuts app, Siri, the Action button — and automations: tap an NFC tag (the one on the plunge
// tub), a Focus turning on or off, arriving somewhere. Goes to the Mac (PUT /api/habits/<slug>/checkin, gubernos); without
// the Mac it waits in the outbox (Gubernos/Outbox.swift) with the time it was made and reaches the Mac when it's back.
struct HabitEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Habit"
  static let defaultQuery = HabitQuery()
  let id: String
  let title: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

// The habits are read from the vault folder (05_model/habits/*.md: the # heading, active ones only).
struct HabitQuery: EntityStringQuery {
  @MainActor static func all() -> [HabitEntity] {
    guard let vault = VaultStore().folder else { return [] }
    let dir = vault.appendingPathComponent("05_model/habits", isDirectory: true)
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "md" }.compactMap { f -> HabitEntity? in
      guard let text = try? String(contentsOf: f, encoding: .utf8), text.contains("type: habit") else { return nil }
      if let st = text.range(of: #"(?m)^status:\s*(\w+)"#, options: .regularExpression), !text[st].hasSuffix("active") { return nil }
      let title = text.range(of: #"(?m)^#\s+.+$"#, options: .regularExpression).map { String(text[$0].dropFirst(1)).trimmingCharacters(in: .whitespaces) }
      return HabitEntity(id: f.deletingPathExtension().lastPathComponent, title: title ?? f.deletingPathExtension().lastPathComponent)
    }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
  }
  func entities(for identifiers: [String]) async throws -> [HabitEntity] { await Self.all().filter { identifiers.contains($0.id) } }
  func suggestedEntities() async throws -> [HabitEntity] { await Self.all() }
  func entities(matching string: String) async throws -> [HabitEntity] { await Self.all().filter { $0.title.localizedCaseInsensitiveContains(string) } }
}

enum HabitMark: String, AppEnum {
  case done, minimum, skip
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mark"
  static let caseDisplayRepresentations: [HabitMark: DisplayRepresentation] = [.done: "Done", .minimum: "Done — the minimum", .skip: "Skip today"]
}

struct LogHabitIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a habit"
  static let description = IntentDescription("Check a habit off for today (or skip it), e.g. from an NFC tag or a Focus automation. A value (minutes, ml, steps) counts towards its target.")
  static let openAppWhenRun = false

  @Parameter(title: "Habit") var habit: HabitEntity
  @Parameter(title: "Mark", default: .done) var mark: HabitMark
  @Parameter(title: "Value", description: "Optional: minutes, ml, steps… for a habit with a target") var value: Double?

  static var parameterSummary: some ParameterSummary { Summary("\(\.$mark) \(\.$habit)") { \.$value } }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let day = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }()
    var body: [String: Any] = ["date": day]
    switch mark {
    case .done: if let value { body["value"] = value } else { body["done"] = true }
    case .minimum: body["minimum"] = true
    case .skip: body["skip"] = true
    }
    let json = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8) ?? "{}"
    let path = "/api/habits/\(habit.id)/checkin"
    let said = mark == .skip ? "Skipped today" : mark == .minimum ? "✓ Minimum" : "✓"
    // the Mac first (3 s)
    var text = (UserDefaults.standard.string(forKey: "macAddress") ?? "").trimmingCharacters(in: .whitespaces)
    if !text.isEmpty, !text.contains("://") { text = "https://\(text)" }
    if let base = URL(string: text), !text.isEmpty, let url = URL(string: path, relativeTo: base) {
      var req = URLRequest(url: url, timeoutInterval: 3)
      req.addMacToken()
      req.httpMethod = "PUT"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = Data(json.utf8)
      if let (_, resp) = try? await URLSession.shared.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode {
        if (200..<300).contains(code) { return .result(dialog: "\(said) \(habit.title)") }
        if code < 500 { return .result(dialog: "The Mac said no (\(code)) — is \(habit.title) still an active habit?") }
      }
    }
    // no Mac: queue it (gubernos's offline queue format) with the time it was made
    let store = VaultStore(), file = store.dataDir.appendingPathComponent("outbox.json")
    var ops = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }) ?? []
    ops.append(["method": "PUT", "url": path, "body": json, "at": ISO8601DateFormatter().string(from: Date()), "why": "logged from a shortcut without the Mac"])
    try JSONSerialization.data(withJSONObject: ops).write(to: file, options: .atomic)
    return .result(dialog: "\(said) \(habit.title) — saved; it reaches your Mac when it's back")
  }
}

// Opens the app on the Protocol screen (AM / PM, habits).
struct OpenProtocolIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Protocol"
  static let openAppWhenRun = true
  @MainActor
  func perform() async throws -> some IntentResult {
    Reminders.shared.openHash?("#/day") ?? { Reminders.shared.queueHash("#/day") }()
    return .result()
  }
}
