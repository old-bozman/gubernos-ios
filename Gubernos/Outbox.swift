import Foundation
import UserNotifications
import CryptoKit

// Edits made offline (the web app's local mode queues them in gubernos-data/outbox.json — gubernos local/boot.js) are sent
// to the Mac in order when it is reachable again, before the app switches to the Mac's page. The Mac stays the only
// writer of existing vault files, so there are no iCloud conflict copies. A 404 is retried on the next flushes (iCloud
// may not have brought a task created on the phone to the Mac yet); edits the Mac refuses are reported once.
enum Outbox {
  struct Result { var applied = 0; var failed: [String] = []; var left = 0 }

  // The queue has several writers: the page (ops queue / settleQueue, WebView.swift), notification buttons, the watch, Siri,
  // the widget's queue, and the flush. Each adds to its end, or settles the first ones it has read; nobody writes back a
  // copy read earlier (2026-12-23: a Done from a notification was lost at the page's next change).
  private static let lock = NSLock()
  static var changed: (@MainActor () -> Void)? // set by the web view: the open page takes in what was added outside it

  static func read(_ dataDir: URL) -> [[String: Any]] { lock.withLock { load(file(dataDir)) } }
  static func add(_ ops: [[String: Any]], dataDir: URL) {
    guard !ops.isEmpty else { return }
    lock.withLock { save(load(file(dataDir)) + ops, file(dataDir)) }
  }
  // the first `count` are dealt with, `keep` of them stay; what was added meanwhile follows
  static func settle(_ count: Int, keep: [[String: Any]], dataDir: URL) {
    lock.withLock { save(keep + load(file(dataDir)).dropFirst(count), file(dataDir)) }
  }
  // this iPhone alone, another folder picked: the first one's changes are set aside, and are back when it is picked again
  static func changeFolder(from old: String, to new: String, dataDir: URL) {
    func aside(_ folder: String) -> URL {
      let name = SHA256.hash(data: Data(folder.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
      return dataDir.appendingPathComponent("outbox-\(name).json")
    }
    lock.withLock {
      save(load(aside(old)) + load(file(dataDir)), aside(old))
      save(load(aside(new)), file(dataDir))
      save([], aside(new))
    }
  }
  static func tellPage() { Task { @MainActor in changed?() } }

  private static func file(_ dataDir: URL) -> URL { dataDir.appendingPathComponent("outbox.json") }
  private static func load(_ file: URL) -> [[String: Any]] {
    (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
  }
  private static func save(_ ops: [[String: Any]], _ file: URL) {
    if ops.isEmpty { try? FileManager.default.removeItem(at: file) }
    else if let out = try? JSONSerialization.data(withJSONObject: ops) { try? out.write(to: file, options: .atomic) }
  }

  // The habits widget queues check-ins made without the Mac in the App Group (Shared/AppGroup.swift): they join this
  // outbox (so the offline app shows them too, local/boot.js replays it) and go to the Mac with the rest.
  static func adoptWidgetQueue(dataDir: URL) {
    let ops = AppGroup.takeQueue()
    guard !ops.isEmpty else { return }
    add(ops, dataDir: dataDir)
    tellPage()
  }

  private static func logFailed(_ text: String, dataDir: URL) {
    let log = dataDir.appendingPathComponent("outbox-failed.log"), line = "\(ISO8601DateFormatter().string(from: Date())) \(text)\n"
    if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() } else { try? line.write(to: log, atomically: true, encoding: .utf8) }
  }

  static func flush(to base: URL, dataDir: URL) async -> Result {
    let ops = read(dataDir)
    guard !ops.isEmpty else { return Result() }
    var result = Result()
    var keep: [[String: Any]] = []
    // each change leaves the queue as soon as the Mac has it: closed halfway, the app goes on from there. One the Mac saved but
    // whose answer never came goes again with the same time: the Mac knows it (gubernos lib/offline-seen.js).
    func settled(_ stays: [[String: Any]] = []) {
      let count = keep.count + 1
      keep += stays
      settle(count, keep: keep, dataDir: dataDir)
    }
    for (i, original) in ops.enumerated() {
      var op = original
      guard let method = op["method"] as? String, let path = op["url"] as? String, let url = URL(string: path, relativeTo: base) else { settled(); continue }
      var req = URLRequest(url: url, timeoutInterval: 15)
      req.addMacToken()
      req.httpMethod = method
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      if let body = op["body"] as? String { req.httpBody = Data(body.utf8) }
      // when it was made on the phone (the Mac stamps completed / saved with it) and why it couldn't go to iCloud directly
      if let at = op["at"] as? String { req.setValue(at, forHTTPHeaderField: "X-Gubernos-At") }
      if let why = op["why"] as? String { req.setValue(why.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "", forHTTPHeaderField: "X-Gubernos-Why") }
      guard let (reply, response) = try? await URLSession.shared.data(for: req) else { result.left = ops.count - i; break } // the Mac is gone again
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      if (200..<300).contains(code) { result.applied += 1; settled(); continue }
      if code >= 500 { result.left = ops.count - i; break }
      let tries = op["tries"] as? Int ?? 0
      if code == 404, tries < 3 { op["tries"] = tries + 1; settled([op]); continue }
      let why = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["error"] as? String ?? "HTTP \(code)"
      result.failed.append("\(method) \(path) — \(why)")
      logFailed(result.failed.last!, dataDir: dataDir)
      settled()
    }
    result.left += keep.count
    if !result.failed.isEmpty {
      let content = UNMutableNotificationContent()
      content.title = "\(result.failed.count) offline change\(result.failed.count == 1 ? "" : "s") couldn't be applied"
      content.body = result.failed.prefix(3).joined(separator: "\n")
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "gubernos-outbox-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
    }
    return result
  }
}
