import Foundation
import UIKit
import os

// The app's own log: what's worth seeing when something goes wrong on a phone that isn't at the Mac (2026-11-10: the
// app hung 30 s with the Mac out of reach, and without Xcode there was no way to see why). Looking for the Mac and what
// was decided, page and offline loads, the page's errors (gubernos app.js phoneLog) — timings and states, never task
// contents. The last 300 lines stay on the phone. They go to the Mac (gubernos lib/device-log.js; a bug report from
// the phone carries their tail, and on someone else's install a report goes to the developer) only when the owner
// shares them: This iPhone → Share the app's log. On by default when the Mac is the developer's own (/api/pair dev);
// anyone else is asked once.
enum AppLog {
  private static let sys = Logger(subsystem: "app.gubernos", category: "applog")
  private static let lock = NSLock()
  private static let file = appDataDir().deletingLastPathComponent().appendingPathComponent("app-log.txt")
  nonisolated(unsafe) private static var lines: [String] = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  private static let stamp: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()
  private static let keep = 300

  static func note(_ text: String) {
    sys.notice("\(text, privacy: .public)") // scripts/sim-test.sh and Console read these too
    lock.lock(); defer { lock.unlock() }
    lines.append("\(stamp.string(from: Date())) \(text.replacingOccurrences(of: "\n", with: " ").prefix(300))")
    if lines.count > keep { lines.removeFirst(lines.count - keep) }
    try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
  }

  static var recent: [String] { lock.lock(); defer { lock.unlock() }; return lines }

  // nil: not asked yet
  static var sharing: Bool? {
    get { UserDefaults.standard.object(forKey: "shareLog") as? Bool }
    set { UserDefaults.standard.set(newValue, forKey: "shareLog") }
  }

  // this phone, without saying who it is: the vendor id's first part
  private static var device: String { String((UIDevice.current.identifierForVendor?.uuidString ?? "iphone").prefix(8)).lowercased() }

  // the whole recent log to the Mac (it keeps the latest), when shared
  static func push(to base: URL) async {
    guard sharing == true else { return }
    var req = URLRequest(url: base.appendingPathComponent("api/device-log"), timeoutInterval: 5)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.addMacToken()
    req.httpBody = try? JSONSerialization.data(withJSONObject: ["device": device, "lines": recent])
    _ = try? await URLSession.shared.data(for: req)
  }
}
