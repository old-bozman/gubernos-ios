import Foundation

// One call to the Mac's API (its address from Settings) — and, when the Mac can't be reached, the offline queue: the
// outbox (Gubernos/Outbox.swift) sends it, with the time it was made, once the Mac is back. Used by notification actions
// (Gubernos/Reminders.swift), the watch (Gubernos/WatchLink.swift) and Siri's "Log a habit" (Gubernos/Intents.swift).
enum Mac {
  struct Reply { let code: Int; let data: Data }

  static func base() -> URL? {
    var text = (UserDefaults.standard.string(forKey: "macAddress") ?? "").trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "https://\(text)" }
    return URL(string: text)
  }

  // nil = the Mac didn't answer (no address, no network, Tailscale off, asleep)
  static func call(_ method: String, _ path: String, body: Data? = nil, type: String = "application/json", at: Date? = nil, timeout: TimeInterval = 8) async -> Reply? {
    guard let base = base(), let url = URL(string: path, relativeTo: base) else { return nil }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.addMacToken()
    req.httpMethod = method
    req.cachePolicy = .reloadIgnoringLocalCacheData
    if let body { req.httpBody = body; req.setValue(type, forHTTPHeaderField: "Content-Type") }
    if let at { req.setValue(ISO8601DateFormatter().string(from: at), forHTTPHeaderField: "X-Gubernos-At") } // made earlier (the watch)
    guard let (data, resp) = try? await URLSession.shared.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode else { return nil }
    return Reply(code: code, data: data)
  }

  enum Outcome { case sent, queued, refused(Int, String) }

  // To the Mac now, or into the outbox if it's away (or failing): a refusal (4xx) is not queued — it would fail again.
  @discardableResult
  static func send(_ method: String, _ path: String, _ body: [String: Any] = [:], at: Date? = nil, why: String) async -> Outcome {
    let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
    if let r = await call(method, path, body: json, at: at) {
      if (200..<300).contains(r.code) { return .sent }
      if r.code < 500 {
        let msg = (try? JSONSerialization.jsonObject(with: r.data) as? [String: Any])?["error"] as? String ?? "HTTP \(r.code)"
        return .refused(r.code, msg)
      }
    }
    queue(["method": method, "url": path, "body": String(data: json, encoding: .utf8) ?? "{}",
           "at": ISO8601DateFormatter().string(from: at ?? Date()), "why": why])
    return .queued
  }

  // the app's outbox (the same file the offline web app queues into, VaultStore.dataDir)
  static let dataDir = appDataDir()
  static func queue(_ op: [String: Any]) {
    let file = dataDir.appendingPathComponent("outbox.json")
    let have = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }) ?? []
    if let out = try? JSONSerialization.data(withJSONObject: have + [op]) { try? out.write(to: file, options: .atomic) }
  }

  static func today(_ d: Date = Date()) -> String { stamp("yyyy-MM-dd", d) }
  static func stamp(_ f: String, _ d: Date) -> String {
    let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = f
    return df.string(from: d)
  }
}
