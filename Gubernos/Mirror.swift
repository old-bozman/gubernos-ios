import Foundation

// The phone's copy of a vault that isn't in iCloud (the default: a plain folder on the Mac). Pulled from the Mac
// (gubernos lib/mirror.js, GET /api/mirror) each time the app reaches it, after the outbox has gone out; offline the
// bundled app runs over it as over a folder the owner picked (VaultStore.offlineFolder). Only the Mac writes it: the
// Bridge refuses offline vault writes on the copy, so local/boot.js keeps them in the outbox for the Mac.
enum Mirror {
  static let dir: URL = appDataDir().deletingLastPathComponent().appendingPathComponent("mirror", isDirectory: true)
  private static let sinceKey = "mirrorSince", fullKey = "mirrorFullAt"

  static func hasFiles() -> Bool { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains { !$0.hasPrefix(".") } }

  // files gone on the Mac (done → archived, moved, deleted) leave the copy; true when one did
  private static func drop(notIn keep: Set<String>, root: String) -> Bool {
    let fm = FileManager.default
    var gone = false
    if let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) {
      for case let url as URL in e where url.pathExtension == "md" {
        let rel = String(url.standardizedFileURL.path.dropFirst(root.count + 1))
        if !keep.contains(rel) { try? fm.removeItem(at: url); gone = true }
      }
    }
    return gone
  }

  // true when the copy changed
  static func pull() async -> Bool {
    let d = UserDefaults.standard, fm = FileManager.default
    // the whole copy once a day (and the first time): anything a since-pull could miss comes back
    let full = !hasFiles() || Date().timeIntervalSince1970 - d.double(forKey: fullKey) > 86400
    let since = full ? 0 : d.double(forKey: sinceKey)
    guard let r = await Mac.call("GET", "/api/mirror?since=\(Int(since))", timeout: 30), r.code == 200,
          let j = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any],
          let files = j["files"] as? [String: [String: Any]], let paths = j["paths"] as? [String], let now = j["now"] as? Double else { return false }
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    // the Mac has the files (and its own backups): the copy stays out of the iPhone's iCloud Backup
    var noBackup = URLResourceValues(); noBackup.isExcludedFromBackup = true
    var folder = dir; try? folder.setResourceValues(noBackup)
    let root = dir.standardizedFileURL.path
    var changed = false
    for (rel, f) in files {
      guard let text = f["text"] as? String else { continue }
      let url = dir.appendingPathComponent(rel)
      guard url.standardizedFileURL.path.hasPrefix(root + "/") else { continue }
      try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard (try? Data(text.utf8).write(to: url, options: .atomic)) != nil else { continue }
      if let m = f["mtime"] as? Double { try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: m / 1000)], ofItemAtPath: url.path) }
      changed = true
    }
    if drop(notIn: Set(paths), root: root) { changed = true }
    d.set(now - 5000, forKey: sinceKey)
    if full { d.set(Date().timeIntervalSince1970, forKey: fullKey) }
    return changed
  }
}
