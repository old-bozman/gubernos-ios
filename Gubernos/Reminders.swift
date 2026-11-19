import Foundation
import UserNotifications

// Local notifications: the web app hands over (op "reminders") every open task with a future `reminder:`, the morning
// plan and evening check-in for today and tomorrow, and the icon badge (the Today count) whenever its data loads —
// online or offline — and iOS rings at those times even with no Mac and no network. Tapping a reminder opens the
// task, a check-in opens its screen. Only notifications this app scheduled ("gubernos-r-…", "gubernos-c-…") are replaced.
// Note: changes made elsewhere reach the phone's schedule the next time the app opens.
@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Reminders()
  static var enabled: Bool {
    get { UserDefaults.standard.object(forKey: "localReminders") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "localReminders"); if !newValue { Task { await shared.clear(prefix: "gubernos-r-") } }; Task { await Push.sendToken() } } // the Mac pushes them instead
  }
  static var checkins: Bool {
    get { UserDefaults.standard.object(forKey: "localCheckins") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "localCheckins"); if !newValue { Task { await shared.clear(prefix: "gubernos-c-") } }; Task { await Push.sendToken() } }
  }
  var openTask: ((String) -> Void)?   // set by the web view
  var openHash: ((String) -> Void)?   // "#/plan" etc.
  private var pendingOpen: String?    // a tap that arrived before the page was ready

  private let center = UNUserNotificationCenter.current()
  private let stamp: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; return f }()

  // items: reminders [{id, title, at: "YYYY-MM-DDTHH:MM" (local), due?}]; checkins: [{id, at, title, body, hash, badge?}];
  // badge: the icon number now → how many notifications are scheduled (-1: notifications not allowed)
  func schedule(_ items: [[String: Any]], checkins: [[String: Any]] = [], badge: Int? = nil) async -> Int {
    #if DEBUG
    // demo recordings (SIMCTL_CHILD_GUBERNOS_DEMO=1): no permission alert over the screens, nothing can tap it away
    if ProcessInfo.processInfo.environment["GUBERNOS_DEMO"] != nil { return -1 }
    #endif
    let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    guard granted else { return -1 }
    if let badge { try? await center.setBadgeCount(max(0, badge)) }
    await clear(prefix: "gubernos-")
    var n = 0
    if Self.enabled {
      for item in items.prefix(50) { // iOS keeps at most 64 pending per app
        guard let id = item["id"] as? String, let title = item["title"] as? String, let at = item["at"] as? String else { continue }
        let content = UNMutableNotificationContent()
        content.title = "⏰ \(title)"
        content.body = (item["due"] as? String).map { "Due \($0)" } ?? "Reminder"
        content.sound = .default
        content.userInfo = ["taskId": id]
        content.categoryIdentifier = Actions.reminder
        if await add("gubernos-r-\(id)-\(at)", at, content) { n += 1 }
      }
    }
    if Self.checkins {
      for c in checkins.prefix(6) {
        guard let id = c["id"] as? String, let title = c["title"] as? String, let at = c["at"] as? String else { continue }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = c["body"] as? String ?? ""
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        if let b = c["badge"] as? Int { content.badge = NSNumber(value: b) } // the new day's Today count
        content.userInfo = ["hash": c["hash"] as? String ?? "#/today", "habit": c["habit"] as? String ?? ""]
        if let cat = c["category"] as? String { content.categoryIdentifier = cat } // the protocol's next habit: Done / Minimum / Skip
        if await add("gubernos-c-\(id)", at, content) { n += 1 }
      }
    }
    return n
  }

  // one reminder (a task added from Siri / Shortcuts): rings even if the app isn't opened before
  func addOne(id: String, title: String, at: String, due: String?) async {
    guard Self.enabled, (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
    let content = UNMutableNotificationContent()
    content.title = "⏰ \(title)"
    content.body = due.map { "Due \($0)" } ?? "Reminder"
    content.sound = .default
    content.userInfo = ["taskId": id]
    content.categoryIdentifier = Actions.reminder
    _ = await add("gubernos-r-\(id)-\(at)", at, content)
  }

  // a screen to open once the page is up (a tapped check-in, gubernos://add before the web view exists)
  func queueHash(_ hash: String) { pendingOpen = "hash:\(hash)" }

  private func add(_ id: String, _ at: String, _ content: UNMutableNotificationContent) async -> Bool {
    guard let date = stamp.date(from: String(at.prefix(16))), date > Date() else { return false }
    let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return (try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))) != nil
  }

  func clear(prefix: String = "gubernos-") async {
    let mine = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
    center.removePendingNotificationRequests(withIdentifiers: mine)
  }

  // the page is up: open the task a notification tap asked for
  func pageReady() {
    guard let p = pendingOpen else { return }
    pendingOpen = nil
    if p.hasPrefix("hash:") { openHash?(String(p.dropFirst(5))) } else { openTask?(p) }
  }

  // show reminders while the app is open too
  // AICODE-NOTE: the completion-handler forms, called on the main thread, not the `async` ones: the system runs an async
  // delegate's completion off the main thread, and UIKit aborts (-[UIApplication _performBlockAfterCATransactionCommitSynchronizes:]
  // "Call must be made on main thread"): every tap on a notification crashed the app (2026-10-31, 2026-11-04).
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
    DispatchQueue.main.async { completion([.banner, .list, .sound]) }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
    nonisolated(unsafe) let response = response, completion = completion
    Task { @MainActor in
      await self.handle(response)
      completion()
    }
  }

  private nonisolated func handle(_ response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    if Actions.all.contains(response.actionIdentifier) { await Actions.perform(response); return } // a button, here or on the watch
    // a push from the Mac (lib/apns.js) carries the page's url: "/#/task/<id>" → "#/task/<id>"
    if let url = info["url"] as? String, let i = url.firstIndex(of: "#") {
      let hash = String(url[i...])
      await MainActor.run { if let open = self.openHash { open(hash) } else { self.pendingOpen = "hash:\(hash)" } }
      return
    }
    if let hash = info["hash"] as? String { await MainActor.run { if let open = self.openHash { open(hash) } else { self.pendingOpen = "hash:\(hash)" } }; return }
    guard let id = info["taskId"] as? String else { return }
    await MainActor.run { if let open = self.openTask { open(id) } else { self.pendingOpen = id } }
  }
}

// Buttons on notifications — on the iPhone and, mirrored, on the watch: they act without opening the app (the Mac now, or
// the outbox when it's away). Local reminders and protocol nudges get them here; the Mac's pushes name the same
// categories (gubernos lib/notify.js: category + taskId / habit in the payload).
enum Actions {
  static let reminder = "GUBERNOS_REMINDER", review = "GUBERNOS_REVIEW", blocked = "GUBERNOS_BLOCKED", habit = "GUBERNOS_HABIT", quit = "GUBERNOS_HABIT_QUIT"
  static let all: Set<String> = ["done", "snooze", "tomorrow", "accept", "accept-close", "sendback", "reply", "h-done", "h-min", "h-skip", "h-kept", "h-slipped"]

  static func register() {
    let a = { (id: String, title: String, icon: String) in UNNotificationAction(identifier: id, title: title, options: [], icon: UNNotificationActionIcon(systemImageName: icon)) }
    let say = { (id: String, title: String, icon: String, hint: String) in
      UNTextInputNotificationAction(identifier: id, title: title, options: [], icon: UNNotificationActionIcon(systemImageName: icon), textInputButtonTitle: "Send", textInputPlaceholder: hint) }
    UNUserNotificationCenter.current().setNotificationCategories([
      UNNotificationCategory(identifier: reminder, actions: [a("done", "Done", "checkmark"), a("snooze", "In 1 hour", "clock"), a("tomorrow", "Tomorrow", "sunrise")], intentIdentifiers: []),
      UNNotificationCategory(identifier: review, actions: [a("accept-close", "Accept & close", "checkmark.circle"), a("accept", "Accept, keep open", "checkmark"),
                                                          say("sendback", "Send back…", "arrow.uturn.backward", "What should the agent change?")], intentIdentifiers: []),
      UNNotificationCategory(identifier: blocked, actions: [say("reply", "Reply…", "text.bubble", "What the agent needs")], intentIdentifiers: []),
      UNNotificationCategory(identifier: habit, actions: [a("h-done", "Done", "checkmark"), a("h-min", "Minimum", "circle.lefthalf.filled"), a("h-skip", "Skip today", "arrow.uturn.right")], intentIdentifiers: []),
      UNNotificationCategory(identifier: quit, actions: [a("h-kept", "Kept", "checkmark.shield"), a("h-slipped", "Slipped", "xmark")], intentIdentifiers: []),
    ])
  }

  static func perform(_ response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    let task = info["taskId"] as? String ?? "", slug = info["habit"] as? String ?? ""
    let text = (response as? UNTextInputNotificationResponse)?.userText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let t = "/api/tasks/\(task.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? task)"
    let h = "/api/habits/\(slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug)/checkin"
    let why = "a notification button"
    var result: Mac.Outcome?
    switch response.actionIdentifier {
    case "done" where !task.isEmpty: result = await Mac.send("POST", "\(t)/complete", why: why)
    case "snooze" where !task.isEmpty:
      let at = Date().addingTimeInterval(3600)
      result = await Mac.send("PATCH", t, ["reminder": Mac.stamp("yyyy-MM-dd'T'HH:mm", at)], why: why)
      if case .refused = result {} else {
        let title = response.notification.request.content.title.replacingOccurrences(of: "⏰ ", with: "")
        await Reminders.shared.addOne(id: task, title: title, at: Mac.stamp("yyyy-MM-dd'T'HH:mm", at), due: nil) // rings in an hour, Mac or not
      }
    case "tomorrow" where !task.isEmpty:
      let next = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
      let hm = Mac.stamp("HH:mm", response.notification.date)
      result = await Mac.send("PATCH", t, ["due": Mac.today(next), "reminder": "\(Mac.today(next))T\(hm)"], why: why)
    case "accept" where !task.isEmpty: result = await Mac.send("POST", "\(t)/accept", [:], why: why)
    case "accept-close" where !task.isEmpty: result = await Mac.send("POST", "\(t)/accept", ["close": true], why: why)
    case "sendback" where !task.isEmpty, "reply" where !task.isEmpty:
      result = await Mac.send("POST", "\(t)/sendback", ["text": text.isEmpty ? "(no comment)" : text], why: why)
    case "h-done" where !slug.isEmpty: result = await Mac.send("PUT", h, ["date": Mac.today(), "done": true], why: why)
    case "h-min" where !slug.isEmpty: result = await Mac.send("PUT", h, ["date": Mac.today(), "minimum": true], why: why)
    case "h-skip" where !slug.isEmpty: result = await Mac.send("PUT", h, ["date": Mac.today(), "skip": true], why: why)
    case "h-kept" where !slug.isEmpty: result = await Mac.send("PUT", h, ["date": Mac.today(), "kept": true], why: why)
    case "h-slipped" where !slug.isEmpty: result = await Mac.send("PUT", h, ["date": Mac.today(), "slipped": true], why: why)
    default: return
    }
    // the Mac said no (the task is gone, the habit paused…): say so — silence would look like it worked
    if case .refused(_, let msg) = result {
      let c = UNMutableNotificationContent()
      c.title = "Couldn't do that"
      c.body = "\(response.notification.request.content.title) — \(msg)"
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "gubernos-act-\(Date().timeIntervalSince1970)", content: c, trigger: nil))
    }
  }
}
