import Foundation

// What the app and its widgets share through the App Group (needs the paid developer team; a free Personal Team has none):
// the Mac's address (the app's Settings), Today / Inbox counts for the widgets (the page sends them, op "counts"), and
// check-ins tapped in the habits widget while the Mac is away — queued here, moved into the app's outbox (Gubernos/Outbox.swift)
// the next time the app comes up, and sent to the Mac with the rest.
extension URLRequest {
  mutating func addMacToken() { if !AppGroup.token.isEmpty { setValue("Bearer \(AppGroup.token)", forHTTPHeaderField: "Authorization") } }
}

enum AppGroup {
  static let id = "group.app.gubernos"
  static let defaults = UserDefaults(suiteName: id)
  static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) }

  static var macAddress: String {
    get { defaults?.string(forKey: "macAddress") ?? "" }
    set { defaults?.set(newValue, forKey: "macAddress") }
  }

  // the Mac's pairing token (gubernos lib/pair.js), from the QR code in the Mac's Settings → Pair a device; every request
  // to the Mac carries it (URLRequest.addMacToken), the web view as the gubernos_token cookie
  static var token: String {
    get { defaults?.string(forKey: "macToken") ?? "" }
    set { defaults?.set(newValue, forKey: "macToken") }
  }

  struct Counts: Codable { var today: Int; var inbox: Int; var overdue: Int; var at: Date }
  static var counts: Counts? {
    get { defaults?.data(forKey: "counts").flatMap { try? JSONDecoder().decode(Counts.self, from: $0) } }
    set { defaults?.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "counts") }
  }

  // the widget's offline queue: the same op format as the app's outbox ({method, url, body, at, why})
  private static var queueFile: URL? { folder?.appendingPathComponent("widget-outbox.json") }
  private static func read(_ f: URL) -> [[String: Any]] {
    (try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
  }
  @discardableResult
  static func queue(_ op: [String: Any]) -> Bool {
    guard let f = queueFile else { return false }
    var err: NSError?
    var ok = false
    NSFileCoordinator().coordinate(writingItemAt: f, options: [], error: &err) { url in
      let ops = read(url) + [op]
      ok = (try? JSONSerialization.data(withJSONObject: ops).write(to: url, options: .atomic)) != nil
    }
    return ok
  }
  // everything queued by the widget, and the queue emptied
  static func takeQueue() -> [[String: Any]] {
    guard let f = queueFile else { return [] }
    var err: NSError?
    var ops: [[String: Any]] = []
    NSFileCoordinator().coordinate(writingItemAt: f, options: [], error: &err) { url in
      ops = read(url)
      if !ops.isEmpty { try? FileManager.default.removeItem(at: url) }
    }
    return ops
  }
  static var queued: Int { queueFile.map { read($0).count } ?? 0 }
}
