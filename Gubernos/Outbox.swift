import Foundation
import UserNotifications

// Edits made offline (the web app's local mode queues them in gubernos-data/outbox.json — gubernos local/boot.js) are sent
// to the Mac in order when it is reachable again, before the app switches to the Mac's page. The Mac stays the only
// writer of existing vault files, so there are no iCloud conflict copies. A 404 is retried on the next flushes (iCloud
// may not have brought a task created on the phone to the Mac yet); edits the Mac refuses are reported once.
enum Outbox {
  struct Result { var applied = 0; var failed: [String] = []; var left = 0 }

  // The habits widget queues check-ins made without the Mac in the App Group (Shared/AppGroup.swift): they join this
  // outbox (so the offline app shows them too, local/boot.js replays it) and go to the Mac with the rest.
  static func adoptWidgetQueue(dataDir: URL) {
    let ops = AppGroup.takeQueue()
    guard !ops.isEmpty else { return }
    let file = dataDir.appendingPathComponent("outbox.json")
    let have = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }) ?? []
    if let out = try? JSONSerialization.data(withJSONObject: have + ops) { try? out.write(to: file, options: .atomic) }
  }

  static func flush(to base: URL, dataDir: URL) async -> Result {
    let file = dataDir.appendingPathComponent("outbox.json")
    guard let data = try? Data(contentsOf: file),
          let ops = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !ops.isEmpty else { return Result() }
    var result = Result()
    var keep: [[String: Any]] = []
    for (i, original) in ops.enumerated() {
      var op = original
      guard let method = op["method"] as? String, let path = op["url"] as? String, let url = URL(string: path, relativeTo: base) else { continue }
      var req = URLRequest(url: url, timeoutInterval: 15)
      req.addMacToken()
      req.httpMethod = method
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      if let body = op["body"] as? String { req.httpBody = Data(body.utf8) }
      // when it was made on the phone (the Mac stamps completed / saved with it) and why it couldn't go to iCloud directly
      if let at = op["at"] as? String { req.setValue(at, forHTTPHeaderField: "X-Gubernos-At") }
      if let why = op["why"] as? String { req.setValue(why.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "", forHTTPHeaderField: "X-Gubernos-Why") }
      guard let (reply, response) = try? await URLSession.shared.data(for: req) else { keep.append(contentsOf: ops[i...]); break } // the Mac is gone again
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      if (200..<300).contains(code) { result.applied += 1; continue }
      if code >= 500 { keep.append(contentsOf: ops[i...]); break }
      let tries = op["tries"] as? Int ?? 0
      if code == 404, tries < 3 { op["tries"] = tries + 1; keep.append(op); continue }
      let why = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["error"] as? String ?? "HTTP \(code)"
      result.failed.append("\(method) \(path) — \(why)")
    }
    result.left = keep.count
    if keep.isEmpty { try? FileManager.default.removeItem(at: file) }
    else if let out = try? JSONSerialization.data(withJSONObject: keep) { try? out.write(to: file, options: .atomic) }
    if !result.failed.isEmpty {
      let log = dataDir.appendingPathComponent("outbox-failed.log")
      let lines = result.failed.map { "\(ISO8601DateFormatter().string(from: Date())) \($0)\n" }.joined()
      if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(Data(lines.utf8)); try? h.close() } else { try? lines.write(to: log, atomically: true, encoding: .utf8) }
      let content = UNMutableNotificationContent()
      content.title = "\(result.failed.count) offline change\(result.failed.count == 1 ? "" : "s") couldn't be applied"
      content.body = result.failed.prefix(3).joined(separator: "\n")
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "gubernos-outbox-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
    }
    return result
  }
}
