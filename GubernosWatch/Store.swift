import Foundation
import UserNotifications
import WatchKit

// What the watch shows: the last voice notes (and what became of them), today's habits by protocol (check-ins), those
// that have a timer, and the timers running — the watch's own and those started on the phone or the Mac (gubernos lib/timers.js). Notes and the
// watch's timers are kept on the watch; habits and the Mac's timers come through the iPhone (op "day") and are cached.
@MainActor
final class Store: ObservableObject {
  static let shared = Store()

  struct Note: Codable, Identifiable, Equatable {
    let id: String
    let at: Date
    var state: String   // sending | delivered | saved | queued | empty
    var text: String
  }
  struct Habit: Codable, Identifiable, Equatable {
    struct Entry: Codable, Equatable { let note: String? }
    struct Auto: Codable, Equatable { let source: String? }
    let slug: String
    let title: String
    let kind: String?
    let timer: Int?
    let minimum: String?
    var state: String?    // done | min | miss | skip | off | free | nil (not yet)
    let due: Bool?
    var entry: Entry?
    let protocol_: String?
    let checkin: String?  // reflection | next-one | by-reflection: checked elsewhere
    let auto: Auto?       // filled in from Health / Oura
    let keystone: Bool?
    enum CodingKeys: String, CodingKey { case slug, title, kind, timer, minimum, state, due, entry, checkin, auto, keystone, protocol_ = "protocol" }
    var id: String { slug }
    var isDone: Bool { state == "done" || state == "min" }
    var isQuit: Bool { kind == "quit" }
    var byHand: Bool { checkin == nil && auto == nil }
    // the lengths to offer: its own, its minimum (when it's minutes), the usual ones
    var lengths: [Int] {
      let min = minimum.flatMap { Int($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s*(m|min|minutes?)$"#, with: "", options: .regularExpression)) }
      return Array(Set([timer, min, 5, 10, 15, 20, 30, 45, 60].compactMap { $0 }.filter { $0 >= 1 && $0 <= 240 })).sorted()
    }
  }
  struct Proto: Codable, Equatable {
    struct Window: Codable, Equatable { let start: String; let end: String }
    let slug: String
    let title: String
    let window: Window?
    let habits: [String]
  }
  // a block of the day: a protocol, or "Day" (habits without one, between the morning and evening protocols)
  struct Group: Identifiable { let id: String; let title: String; let habits: [Habit]; var done: Int { habits.filter(\.isDone).count } }
  struct Clock: Codable, Identifiable, Equatable {
    let id: String
    let slug: String
    let title: String
    let start: Date
    let minutes: Int
    let end: Date
    var state: String   // running | done | stopped | cancelled
    var from: String?
    var running: Bool { state == "running" && end > Date() }
  }

  @Published private(set) var notes: [Note] = []
  @Published private(set) var all: [Habit] = []       // today's habits (due today)
  @Published private(set) var protocols: [Proto] = []
  var habits: [Habit] { all.filter { $0.timer != nil && !$0.isQuit } } // the ones with a countdown
  @Published private(set) var mine: [Clock] = []    // started on the watch
  @Published private(set) var theirs: [Clock] = []  // the Mac's list (phone / Mac / the watch's once synced)
  @Published private(set) var dayError: String?
  @Published private(set) var loading = false
  @Published var recordNow = false                  // the complication, the Action button, Siri → straight to recording
  @Published var showTimer: String?                 // a timer to open (DEBUG test hook)
  @Published var showProtocol = false               // the Protocol complication
  @Published private(set) var epoch = 0             // bumped when the app comes back after a while: the screens start over
  var urlAt: Date?                                  // opened by a link: don't start recording by itself
  var urlHost: String?

  private let defaults = UserDefaults.standard
  private init() {
    notes = load("notes") ?? []
    all = load("all") ?? []
    protocols = load("protocols") ?? []
    mine = (load("mine") as [Clock]?)?.filter { Date().timeIntervalSince($0.start) < 86400 } ?? []
    theirs = load("theirs") ?? []
    newDay()
  }
  private func load<T: Decodable>(_ key: String) -> T? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
  private func keep<T: Encodable>(_ key: String, _ v: T) { defaults.set(try? JSONEncoder().encode(v), forKey: key) }

  // ---------- notes ----------
  func noteSent(id: String, at: Date) {
    notes.insert(Note(id: id, at: at, state: "sending", text: ""), at: 0)
    notes = Array(notes.prefix(10)); keep("notes", notes)
  }
  func noteDelivered(_ id: String) { update(id) { if $0.state == "sending" { $0.state = "delivered" } } }
  func noteResult(_ id: String, text: String, state: String) {
    if !notes.contains(where: { $0.id == id }) { notes.insert(Note(id: id, at: Date(), state: state, text: text), at: 0) }
    update(id) { $0.state = state; $0.text = text }
    WKInterfaceDevice.current().play(state == "empty" ? .failure : .click)
  }
  // a typed / dictated note (Siri): the text is already there
  func noteText(_ text: String) {
    let id = Self.newId("n")
    Link.shared.api("POST", "/api/items", ["text": text, "source": "watch", "suggestion": "note"])
    notes.insert(Note(id: id, at: Date(), state: Link.shared.reachable ? "saved" : "delivered", text: text), at: 0)
    notes = Array(notes.prefix(10)); keep("notes", notes)
  }
  private func update(_ id: String, _ fn: (inout Note) -> Void) {
    guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
    fn(&notes[i]); keep("notes", notes)
  }

  // ---------- habits + timers (through the phone) ----------
  // the cached habits are a day's: on a new day without the Mac they stay, not yet checked (yesterday's ticks would
  // read as today's, and a tap would undo them)
  func newDay() {
    let today = Self.day()
    guard defaults.string(forKey: "dayOf") != today else { return }
    all = all.map { var h = $0; h.state = nil; h.entry = nil; return h }
    keep("all", all); defaults.set(today, forKey: "dayOf")
  }
  static func day(_ d: Date = Date()) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
    return f.string(from: d)
  }
  // back after a while: start from the home screen, as after a restart (a navigation left from yesterday could stop
  // answering taps); a Protocol complication that just opened the app still goes to the protocol
  func startOver() {
    epoch += 1
    if let urlAt, Date().timeIntervalSince(urlAt) < 3, urlHost == "protocol" { showProtocol = true }
  }

  func loadDay() async {
    guard !loading else { return }
    loading = true; defer { loading = false }
    guard let r = await Link.shared.ask(["op": "day"]) else { dayError = habits.isEmpty ? "iPhone not reachable" : nil; return }
    if let e = r["error"] as? String { dayError = e; return }
    dayError = nil
    struct Day: Decodable { let habits: [Habit]?; let protocols: [Proto]? }
    struct Timers: Decodable { let timers: [Clock] }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .custom { d in
      let s = try d.singleValueContainer().decode(String.self)
      let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let v = f.date(from: s) ?? ISO8601DateFormatter().date(from: s) { return v }
      throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "date \(s)"))
    }
    if let d = r["day"] as? Data {
      do { _ = try dec.decode(Day.self, from: d) } catch { wlog.error("day: \(d.count) bytes, \(String(describing: error), privacy: .public)") }
    }
    if let d = r["day"] as? Data, let day = try? dec.decode(Day.self, from: d) {
      all = (day.habits ?? []).filter { $0.due != false && $0.state != "off" }
      protocols = day.protocols ?? []
      keep("all", all); keep("protocols", protocols); defaults.set(Self.day(), forKey: "dayOf")
    }
    if let t = r["timers"] as? Data, let list = try? dec.decode(Timers.self, from: t) {
      theirs = list.timers; keep("theirs", theirs)
      // the Mac knows better what became of the watch's timers (stopped on the phone, finished)
      for (i, m) in mine.enumerated() { if let s = theirs.first(where: { $0.id == m.id }) { mine[i].state = s.state } }
      keep("mine", mine)
    }
    Alarm.shared.schedule(running)
  }

  // ---------- protocol (check-ins) ----------
  // AM / Day / PM in the day's order; the block that is now comes first
  var groups: [Group] {
    let bySlug = Dictionary(all.map { ($0.slug, $0) }, uniquingKeysWith: { a, _ in a })
    let timed = protocols.filter { $0.window != nil }.sorted { ($0.window?.start ?? "") < ($1.window?.start ?? "") }
    let inProto = Set(timed.flatMap(\.habits))
    var out = timed.map { p in Group(id: p.slug, title: p.title, habits: p.habits.compactMap { bySlug[$0] }) }
    let day = Group(id: "day", title: "Day", habits: all.filter { !inProto.contains($0.slug) })
    out.insert(day, at: min(1, out.count))
    out = out.filter { !$0.habits.isEmpty }
    if let i = out.firstIndex(where: { $0.id == currentGroupId }), i > 0 { out.insert(out.remove(at: i), at: 0) }
    return out
  }
  // before the end of the morning protocol → it; from the start of the evening one → it; in between → Day
  var currentGroupId: String {
    let f = DateFormatter(); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
    let now = f.string(from: Date())
    let timed = protocols.filter { $0.window != nil }.sorted { $0.window!.start < $1.window!.start }
    guard let first = timed.first, let last = timed.last else { return "day" }
    if now < first.window!.end { return first.slug }
    if now >= last.window!.start { return last.slug }
    return timed.first { $0.window!.start <= now && now < $0.window!.end }?.slug ?? "day"
  }
  var current: Group? { groups.first }

  // body: {done}, {clear}, {minimum}, {skip}, {kept}, {slipped} (gubernos PUT /api/habits/:slug/checkin)
  func checkIn(_ h: Habit, _ body: [String: Any]) {
    guard let i = all.firstIndex(where: { $0.slug == h.slug }) else { return }
    let state: String?, note: String?
    if body["clear"] != nil { state = nil; note = nil }
    else if body["skip"] != nil { state = "skip"; note = "skipped" }
    else if body["minimum"] != nil { state = "min"; note = "minimum" }
    else if body["slipped"] != nil { state = "miss"; note = "slipped" }
    else { state = "done"; note = body["kept"] != nil ? "kept" : nil }
    all[i].state = state; all[i].entry = state == nil ? nil : Habit.Entry(note: note)
    keep("all", all)
    Link.shared.api("PUT", "/api/habits/\(h.slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? h.slug)/checkin", body)
    WKInterfaceDevice.current().play(state == "done" || state == "min" ? .success : .click)
  }

  // opening the app records a note (the setting) — unless a link opened it (the Protocol complication)
  func autoRecord() {
    guard UserDefaults.standard.object(forKey: "recordOnOpen") as? Bool ?? true, running.isEmpty else { return } // not in the middle of a timer
    Task {
      try? await Task.sleep(for: .milliseconds(400))
      if let urlAt, Date().timeIntervalSince(urlAt) < 3 { return }
      recordNow = true
    }
  }

  var running: [Clock] {
    let ids = Set(mine.map(\.id))
    return (mine + theirs.filter { !ids.contains($0.id) }).filter(\.running).sorted { $0.end < $1.end }
  }
  func clock(_ id: String) -> Clock? { mine.first { $0.id == id } ?? theirs.first { $0.id == id } }

  @discardableResult
  func start(_ h: Habit, minutes: Int) -> Clock {
    let now = Date()
    let c = Clock(id: Self.newId("w", h.slug), slug: h.slug, title: h.title, start: now, minutes: minutes, end: now.addingTimeInterval(Double(minutes) * 60), state: "running", from: "watch")
    // one per habit, as on the Mac
    for old in running where old.slug == h.slug { stop(old) }
    mine.append(c); keep("mine", mine)
    Link.shared.api("POST", "/api/habits/\(h.slug)/timer", ["id": c.id, "start": ISO8601DateFormatter().string(from: now), "minutes": minutes, "from": "watch"])
    Task { await Self.ring(c) }
    Alarm.shared.schedule(running)
    WKInterfaceDevice.current().play(.start)
    return c
  }
  func stop(_ c: Clock) {
    Link.shared.api("POST", "/api/timers/\(c.id)/stop", ["at": ISO8601DateFormatter().string(from: Date())])
    set(c.id, "stopped")
    Alarm.shared.schedule(running)
  }
  func cancel(_ c: Clock) {
    Link.shared.api("POST", "/api/timers/\(c.id)/cancel", [:])
    set(c.id, "cancelled")
    Alarm.shared.schedule(running)
  }
  private func set(_ id: String, _ state: String) {
    if let i = mine.firstIndex(where: { $0.id == id }) { mine[i].state = state; keep("mine", mine) }
    if let i = theirs.firstIndex(where: { $0.id == id }) { theirs[i].state = state; keep("theirs", theirs) }
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["timer-\(id)"])
  }

  // the end rings on the watch itself (the Mac counts the minutes; it doesn't push for a watch timer)
  private static func ring(_ c: Clock) async {
    #if DEBUG
    if ProcessInfo.processInfo.environment["GUBERNOS_TEST_TIMER"] != nil { return } // the simulator's permission prompt would cover the screen
    #endif
    let center = UNUserNotificationCenter.current()
    guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
    let content = UNMutableNotificationContent()
    content.title = "✓ \(c.title)"
    content.body = "\(c.minutes) min — counted for today"
    content.sound = .default
    content.interruptionLevel = .timeSensitive
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, c.end.timeIntervalSinceNow), repeats: false)
    try? await center.add(UNNotificationRequest(identifier: "timer-\(c.id)", content: content, trigger: trigger))
  }

  // ids the Mac accepts ([\w.-], up to 64); Int64: Int is 32-bit on the watch (arm64_32)
  static func newId(_ prefix: String, _ slug: String = "") -> String {
    let base = "\(prefix)\(String(Int64(Date().timeIntervalSince1970 * 1000), radix: 36))"
    return String((slug.isEmpty ? base : "\(base)-\(slug)").prefix(64))
  }
}
