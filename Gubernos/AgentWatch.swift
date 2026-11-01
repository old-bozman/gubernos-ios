import BackgroundTasks
import UserNotifications

// "Agent finished / blocked" when the Mac can't push (no APNs key there, or no token yet — Gubernos/Push.swift): the app looks itself. iOS wakes it now and
// then in the background (background app refresh: when is up to iOS — from ~15 minutes to a few hours, more often for
// an app used every day) and when it comes to the foreground; it asks the Mac's /api/state, and a task that moved to
// review or blocked since the last look rings as a local notification (tap → the task, via Reminders). The first look
// only records the states. The Mac out of reach → nothing to compare, try next time.
@MainActor
enum AgentWatch {
  static let taskId = "app.gubernos.agents"
  private static let statesKey = "agentStates"
  static var enabled: Bool {
    get { UserDefaults.standard.object(forKey: "agentNotify") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "agentNotify"); if newValue { schedule() } }
  }

  // at launch, before the app finishes starting (BGTaskScheduler requires it)
  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
      guard let task = task as? BGAppRefreshTask else { return }
      Task { @MainActor in
        schedule() // the next one first: a run cut short must not end the chain
        let work = Task { await check() }
        task.expirationHandler = { work.cancel() }
        await work.value
        task.setTaskCompleted(success: true)
      }
    }
  }

  // ask iOS for the next background run (no earlier than in 15 minutes)
  static func schedule() {
    guard enabled else { return }
    let req = BGAppRefreshTaskRequest(identifier: taskId)
    req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(req)
  }

  // compare the agents' tasks with the last look; ring for each one now waiting for the owner. With the app open
  // (ring: false) only the look is recorded: the owner sees the states on screen.
  static func check(ring shouldRing: Bool = true) async {
    guard enabled, let base = macURL() else { return }
    var req = URLRequest(url: base.appendingPathComponent("api/state"), timeoutInterval: 10)
    req.addMacToken()
    req.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tasks = json["tasks"] as? [[String: Any]] else { return }
    let prev = UserDefaults.standard.dictionary(forKey: statesKey) as? [String: String]
    var now: [String: String] = [:]
    var ring: [(id: String, title: String, state: String)] = []
    for t in tasks {
      guard let id = t["id"] as? String, (t["assigned"] as? String) == "agent", (t["status"] as? String) != "done" else { continue }
      let state = t["agent_state"] as? String ?? "queued"
      now[id] = state
      if let prev, prev[id] != state, state == "review" || state == "blocked" { ring.append((id, t["title"] as? String ?? "A task", state)) }
    }
    UserDefaults.standard.set(now, forKey: statesKey)
    guard shouldRing, !Push.live, !ring.isEmpty, (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
    for r in ring.prefix(5) {
      let content = UNMutableNotificationContent()
      content.title = r.state == "review" ? "✦ Agent finished: \(r.title)" : "✦ Agent is blocked: \(r.title)"
      content.body = r.state == "review" ? "Ready for your review" : "It needs something from you"
      content.sound = .default
      content.userInfo = ["taskId": r.id]
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "gubernos-a-\(r.id)-\(r.state)", content: content, trigger: nil))
    }
  }

  private static func macURL() -> URL? {
    var text = (UserDefaults.standard.string(forKey: "macAddress") ?? "").trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "https://\(text)" }
    return URL(string: text)
  }
}
