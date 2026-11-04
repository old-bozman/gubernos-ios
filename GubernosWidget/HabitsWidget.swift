import AppIntents
import SwiftUI
import WidgetKit

// "Gubernos Habits": the protocol on now (AM, Day or PM, by the protocols' windows) with done x/y and its open habits; tap a
// habit to check it off (an interactive widget). Small = x/y and the next habit, medium = 3 habits, large = 8; lock
// screen = x/y. The data comes from the Mac (GET /api/day, PUT /api/habits/<slug>/checkin, gubernos lib/habits.js), the
// same as the app's Protocol screen.
// The Mac's address comes from the app's Settings through the App Group (Shared/AppGroup.swift); Edit Widget can still set
// another one. The last answer from the Mac is kept in the extension's own defaults; when the Mac is unreachable it is
// shown with "as of HH:MM" (only if it is from today), and a tap then checks the habit off on the widget at once and
// queues the check-in in the App Group — the app moves it into its outbox (Gubernos/Outbox.swift) and the Mac gets it later.

struct HabitsConfig: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Habits"
  static let description = IntentDescription("Today's habits from your Mac.")

  @Parameter(title: "Mac address", description: "Empty = the one in the app's Settings; or another, e.g. your-mac.tailnet.ts.net")
  var mac: String?
}

// What the widget takes from GET /api/day (gubernos dayView); everything else in the answer is ignored.
struct HabitsDay: Codable {
  struct Window: Codable { let start: String; let end: String }
  // one group of summary: a protocol (AM, PM) or Day (habits with no protocol); only what is due that day
  struct Part: Codable {
    let protocolSlug: String?
    let name: String
    let window: Window?
    let total: Int
    var done: Int
    enum CodingKeys: String, CodingKey { case protocolSlug = "protocol", name, window, total, done }
  }
  struct Habit: Codable {
    struct Auto: Codable { let spec: String? }
    let slug: String
    let title: String
    let kind: String?
    let protocolSlug: String?
    let checkin: String?
    let due: Bool?
    var state: String?
    let auto: Auto?
    enum CodingKeys: String, CodingKey { case slug, title, kind, protocolSlug = "protocol", checkin, due, state, auto }
  }
  // the day's #1 (GET /api/day plan.one, oneDone): the day is won when it's done
  struct Plan: Codable { struct One: Codable { let text: String? }; let one: One? }
  let date: String
  let enabled: Bool
  var summary: [Part]?
  var habits: [Habit]?
  var plan: Plan? = nil
  var oneDone: Bool? = nil

  // The group on now: the protocol whose window holds the time; before the first window → the first, after the last →
  // the last; between them → Day, or the next protocol when nothing is due in Day.
  func part(at date: Date) -> Part? {
    let parts = (summary ?? []).filter { $0.total > 0 }
    guard !parts.isEmpty else { return nil }
    let now = HabitsStore.hm(date)
    let timed = parts.filter { $0.window != nil }
    if let p = timed.first(where: { $0.window!.start <= now && now < $0.window!.end }) { return p }
    if let first = timed.first, now < first.window!.start { return first }
    if let last = timed.last, now >= last.window!.end { return last }
    return parts.first(where: { $0.window == nil }) ?? timed.first(where: { now < $0.window!.start }) ?? parts[0]
  }

  // The group's habits still to do, in protocol order; the ones filled in automatically (Health, Oura) last.
  func open(in part: Part) -> [Habit] {
    let mine = (habits ?? []).filter { h in
      guard h.protocolSlug == part.protocolSlug, h.checkin == nil, h.due != false else { return false }
      if ["done", "min", "skip"].contains(h.state ?? "") { return false }
      return !(h.kind == "quit" && h.state == "miss") // slipped
    }
    return mine.filter { $0.auto == nil } + mine.filter { $0.auto != nil }
  }
}

enum HabitsStore {
  static var defaults: UserDefaults { .standard } // the extension's own, not the app's

  static func base(_ text: String?) -> URL? {
    var t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    if !t.contains("://") { t = "https://\(t)" }
    return URL(string: t)
  }

  private static func format(_ f: String, _ d: Date) -> String {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = f
    return df.string(from: d)
  }
  static func today() -> String { format("yyyy-MM-dd", Date()) }
  static func hm(_ d: Date) -> String { format("HH:mm", d) }
  // "06:30" on the day of `d`
  static func time(_ hm: String, on d: Date) -> Date? {
    let p = hm.split(separator: ":").compactMap { Int($0) }
    guard p.count == 2 else { return nil }
    return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: d)
  }

  static func cached() -> (day: HabitsDay, at: Date)? {
    guard let data = defaults.data(forKey: "habits.day"), let day = try? JSONDecoder().decode(HabitsDay.self, from: data) else { return nil }
    return (day, defaults.object(forKey: "habits.at") as? Date ?? .distantPast)
  }
  static func keep(_ day: HabitsDay, at: Date = Date()) {
    guard let data = try? JSONEncoder().encode(day) else { return }
    defaults.set(data, forKey: "habits.day")
    defaults.set(at, forKey: "habits.at")
  }
  // a check-in made without the Mac: shown on the widget right away (the Mac's answer replaces it once it's back)
  static func markLocally(_ slug: String) {
    guard let c = cached() else { return }
    var day = c.day
    guard let i = day.habits?.firstIndex(where: { $0.slug == slug }) else { return }
    guard !["done", "min"].contains(day.habits?[i].state ?? "") else { return }
    day.habits?[i].state = "done"
    let group = day.habits?[i].protocolSlug
    if let j = day.summary?.firstIndex(where: { $0.protocolSlug == group }) { day.summary?[j].done += 1 }
    keep(day, at: c.at)
  }

  // the widget's own address (Edit Widget), else the app's (App Group)
  static func mac(_ configured: String?) -> String? {
    let own = (configured ?? "").trimmingCharacters(in: .whitespaces)
    if !own.isEmpty { return own }
    let app = AppGroup.macAddress.trimmingCharacters(in: .whitespaces)
    return app.isEmpty ? nil : app
  }

  static func decode(_ data: Data, _ resp: URLResponse) -> HabitsDay? {
    guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
    return try? JSONDecoder().decode(HabitsDay.self, from: data)
  }

  // The widget's state now: fresh from the Mac, else today's last answer marked offline.
  static func entry(mac configured: String?) async -> HabitsEntry {
    let mac = mac(configured)
    guard let base = base(mac) else { return HabitsEntry(date: .now, mac: nil, day: nil, asOf: nil, status: .noMac) }
    var req = URLRequest(url: base.appendingPathComponent("api/day"), timeoutInterval: 8)
    req.addMacToken()
    req.cachePolicy = .reloadIgnoringLocalCacheData
    if let (data, resp) = try? await URLSession.shared.data(for: req), let day = decode(data, resp) {
      keep(day)
      return HabitsEntry(date: .now, mac: mac, day: day, asOf: .now, status: .ok)
    }
    let old = cached()
    let usable = old?.day.date == today() ? old : nil
    return HabitsEntry(date: .now, mac: mac, day: usable?.day, asOf: usable?.at, status: .offline)
  }
}

struct HabitsEntry: TimelineEntry {
  enum Status { case ok, noMac, offline }
  let date: Date
  let mac: String?
  let day: HabitsDay?
  let asOf: Date?
  let status: Status

  func at(_ d: Date) -> HabitsEntry { HabitsEntry(date: d, mac: mac, day: day, asOf: asOf, status: status) }

  // the widget gallery and the loading placeholder
  static var sample: HabitsEntry {
    let h = { (slug: String, title: String) in
      HabitsDay.Habit(slug: slug, title: title, kind: "build", protocolSlug: "am", checkin: nil, due: true, state: nil, auto: nil)
    }
    let day = HabitsDay(date: HabitsStore.today(), enabled: true,
                        summary: [HabitsDay.Part(protocolSlug: "am", name: "AM", window: nil, total: 8, done: 5)],
                        habits: [h("cold-plunge", "Cold plunge"), h("journal", "Journal"), h("learn-wisdom", "Learn wisdom")],
                        plan: HabitsDay.Plan(one: HabitsDay.Plan.One(text: "Ship the release")), oneDone: false)
    return HabitsEntry(date: .now, mac: nil, day: day, asOf: nil, status: .ok)
  }
}

struct HabitsProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> HabitsEntry { .sample }

  func snapshot(for configuration: HabitsConfig, in context: Context) async -> HabitsEntry {
    if context.isPreview, HabitsStore.base(HabitsStore.mac(configuration.mac)) == nil { return .sample }
    return await HabitsStore.entry(mac: configuration.mac)
  }

  // Asks the Mac again every 30 min (and after each tap). The same answer is repeated at every protocol window start / end
  // within that half hour, so AM → Day → PM switches on time.
  func timeline(for configuration: HabitsConfig, in context: Context) async -> Timeline<HabitsEntry> {
    let first = await HabitsStore.entry(mac: configuration.mac)
    if first.status == .noMac { return Timeline(entries: [first], policy: .never) } // Edit Widget, or the address set in the app, reloads it
    let until = first.date.addingTimeInterval(30 * 60)
    let edges = (first.day?.summary ?? []).compactMap { $0.window }.flatMap { [$0.start, $0.end] }
      .compactMap { HabitsStore.time($0, on: first.date) }.filter { $0 > first.date && $0 < until }
    return Timeline(entries: [first] + Set(edges).sorted().map { first.at($0) }, policy: .after(until))
  }
}

// A tap on a habit in the widget: done for today (a quit habit: kept). Runs in the extension; the widget reloads after it.
struct CheckHabitIntent: AppIntent {
  static let title: LocalizedStringResource = "Check a habit off (widget)"
  static let isDiscoverable = false

  @Parameter(title: "Habit") var slug: String
  @Parameter(title: "Mac address") var mac: String
  @Parameter(title: "Quit habit") var quit: Bool

  init() {}
  init(slug: String, mac: String, quit: Bool) {
    self.slug = slug
    self.mac = mac
    self.quit = quit
  }

  func perform() async throws -> some IntentResult {
    guard let base = HabitsStore.base(mac) else { return .result() }
    var req = URLRequest(url: base.appendingPathComponent("api/habits/\(slug)/checkin"), timeoutInterval: 8)
    req.addMacToken()
    req.httpMethod = "PUT"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let body: [String: Any] = quit ? ["date": HabitsStore.today(), "kept": true] : ["date": HabitsStore.today(), "done": true]
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    // the answer is the day as it is now (dayView): kept, so the widget is right even if the reload can't reach the Mac
    if let (data, resp) = try? await URLSession.shared.data(for: req) {
      if let day = HabitsStore.decode(data, resp) { HabitsStore.keep(day); return .result() }
      if let code = (resp as? HTTPURLResponse)?.statusCode, code < 500 { return .result() } // the Mac said no: nothing to queue
    }
    // no Mac: on the widget now, to the Mac later (the app's outbox, in the gubernos offline queue format)
    let json = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? "{}"
    if AppGroup.queue(["method": "PUT", "url": "/api/habits/\(slug)/checkin", "body": json, "at": ISO8601DateFormatter().string(from: Date()), "why": "checked in the widget without the Mac"]) {
      HabitsStore.markLocally(slug)
    }
    return .result()
  }
}

// The day's status first — #1 and every group's x/y (the one on now highlighted) — then the open habits of the group on
// now, tappable. Small: the status and the next habit; medium: the status beside 3 habits; large: the status over 8.
struct HabitsWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: HabitsEntry

  var body: some View {
    if let day = entry.day, day.enabled, let part = day.part(at: entry.date) {
      switch family {
      case .accessoryCircular:
        Gauge(value: Double(part.done), in: 0...Double(max(part.total, 1))) { Text(part.name) } currentValueLabel: { Text("\(part.done)") }
          .gaugeStyle(.accessoryCircular)
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          Text(parts(day).map { "\($0.name) \($0.done)/\($0.total)" }.joined(separator: " · ")).font(.headline).minimumScaleFactor(0.7).lineLimit(1)
          Text(day.open(in: part).first.map { "Next: \($0.title)" } ?? "\(part.name) done").font(.caption).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      case .systemSmall:
        VStack(alignment: .leading, spacing: 5) {
          status(day, now: part)
          Spacer(minLength: 0)
          if let next = day.open(in: part).first { row(next, lines: 1) } else { allDone(part) }
          offline
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      case .systemMedium:
        HStack(alignment: .top, spacing: 12) {
          VStack(alignment: .leading, spacing: 5) { status(day, now: part); Spacer(minLength: 0); offline }.frame(width: 128)
          habits(day, part, rows: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      default:
        VStack(alignment: .leading, spacing: 8) {
          status(day, now: part)
          Divider().overlay(.white.opacity(0.2))
          habits(day, part, rows: 8)
          offline
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    } else {
      notice
    }
  }

  private var live: Bool { entry.status == .ok && entry.mac != nil }
  private func parts(_ day: HabitsDay) -> [HabitsDay.Part] { (day.summary ?? []).filter { $0.total > 0 } }

  // #1 of the day, then a line per group: name, a bar, x/y — the group on now in orange, a finished one in green
  private func status(_ day: HabitsDay, now: HabitsDay.Part) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let one = day.plan?.one?.text, !one.isEmpty {
        HStack(spacing: 4) {
          Image(systemName: day.oneDone == true ? "checkmark.circle.fill" : "1.circle").foregroundStyle(day.oneDone == true ? .green : .orange)
          Text(one).foregroundStyle(.white).lineLimit(1)
        }
        .font(.caption.weight(.semibold))
      }
      ForEach(parts(day), id: \.name) { p in
        let full = p.done >= p.total, on = p.name == now.name
        HStack(spacing: 6) {
          Text(p.name).font(.caption.weight(on ? .bold : .regular)).foregroundStyle(on ? .orange : .white.opacity(0.8)).frame(width: 30, alignment: .leading)
          ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).tint(full ? .green : on ? .orange : .white.opacity(0.5))
          Text("\(p.done)/\(p.total)").font(.caption.monospacedDigit()).foregroundStyle(full ? .green : .white)
        }
      }
    }
  }

  private func habits(_ day: HabitsDay, _ part: HabitsDay.Part, rows: Int) -> some View {
    let open = day.open(in: part)
    return VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 5) {
      Text(open.isEmpty ? part.name : "\(part.name) · next").font(.caption2).foregroundStyle(.white.opacity(0.6))
      if open.isEmpty { allDone(part) }
      ForEach(Array(open.prefix(rows)), id: \.slug) { row($0, lines: 1) }
      if open.count > rows { Text("+\(open.count - rows) more").font(.caption2).foregroundStyle(.white.opacity(0.6)) }
      Spacer(minLength: 0)
    }
  }

  @ViewBuilder
  private func row(_ h: HabitsDay.Habit, lines: Int) -> some View {
    let label = HStack(spacing: 6) {
      Image(systemName: h.kind == "quit" ? "shield" : "circle").foregroundStyle(.orange)
      Text(h.title).font(.caption).foregroundStyle(.white).lineLimit(lines)
      Spacer(minLength: 0)
      if h.auto != nil { Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.white.opacity(0.4)) } // fills itself
    }
    if let mac = entry.mac, live || entry.status == .offline { // offline: queued for the Mac (CheckHabitIntent)
      Button(intent: CheckHabitIntent(slug: h.slug, mac: mac, quit: h.kind == "quit")) { label }.buttonStyle(.plain)
    } else {
      label
    }
  }

  private func allDone(_ part: HabitsDay.Part) -> some View {
    Label("\(part.name) done", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
  }

  // "offline · as of 08:12" when the Mac didn't answer (a tap then waits for the Mac)
  @ViewBuilder private var offline: some View {
    if entry.status == .offline, let at = entry.asOf {
      Text("offline · as of \(HabitsStore.hm(at))").font(.caption2).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
    }
  }

  // No numbers to show: the address isn't set, the Mac can't be reached (and nothing from today), habits are off.
  private var noticeIcon: String {
    switch entry.status {
    case .noMac: return "gearshape"
    case .offline: return "wifi.slash"
    case .ok: return "sunrise.fill"
    }
  }
  private var noticeText: String {
    switch entry.status {
    case .noMac: return "Set your Mac's address in \(Brand.name) → Settings"
    case .offline: return "Can't reach your Mac. Tap to open \(Brand.name)"
    case .ok: return entry.day?.enabled == false ? "Habits are off (\(Brand.name) Settings)" : "Nothing due today"
    }
  }

  @ViewBuilder
  private var notice: some View {
    switch family {
    case .accessoryCircular:
      ZStack { AccessoryWidgetBackground(); Image(systemName: noticeIcon).font(.title3) }
    case .accessoryRectangular:
      Label(entry.status == .noMac ? "Set Mac address" : entry.status == .offline ? "Mac offline" : "Habits", systemImage: noticeIcon).font(.headline)
    default:
      VStack(alignment: .leading, spacing: 6) {
        Image(systemName: noticeIcon).font(.system(size: 28, weight: .semibold)).foregroundStyle(.orange)
        Spacer(minLength: 0)
        Text("Habits").font(.headline).foregroundStyle(.white)
        Text(noticeText).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(3)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
  }
}

struct HabitsWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "Habits", intent: HabitsConfig.self, provider: HabitsProvider()) { entry in
      HabitsWidgetView(entry: entry)
        .widgetURL(URL(string: "gubernos://protocol"))
        .containerBackground(for: .widget) { Color(red: 0.12, green: 0.12, blue: 0.14) }
    }
    .configurationDisplayName("\(Brand.name) Habits" as String) // a plain String: WidgetKit aborts on formatted text ("Formatted text for configurationDisplayName is not supported")
    .description("The protocol on now: done x/y; tap a habit to check it off.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
  }
}
