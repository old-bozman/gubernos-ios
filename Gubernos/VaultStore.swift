import Foundation

// The app's own files (settings, outbox, watch notes).
func appDataDir() -> URL {
  let fm = FileManager.default, base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  let d = base.appendingPathComponent("gubernos-data", isDirectory: true)
  try? fm.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

// The vault folder in iCloud the owner picked (Obsidian's or iCloud Drive's), kept as a bookmark across launches,
// and the app's own data (settings) in Application Support. All file access is coordinated (NSFileCoordinator) so
// iCloud and other apps (Obsidian) see consistent files.
@MainActor
final class VaultStore: ObservableObject {
  @Published private(set) var folder: URL?
  @Published private(set) var lastError: String?
  // no folder picked, but the Mac has handed over its copy (Gubernos/Mirror.swift): offline the app runs over that
  @Published private(set) var mirrored = Mirror.hasFiles()
  var offlineFolder: URL? { folder ?? (mirrored ? Mirror.dir : nil) }
  var isMirror: Bool { folder == nil && mirrored }
  var isReady: Bool { offlineFolder != nil }
  func mirrorUpdated() { mirrored = Mirror.hasFiles() }
  private let key = "vaultBookmark"
  nonisolated var cacheFile: URL { dataDir.deletingLastPathComponent().appendingPathComponent("vault-cache.json") }
  let dataDir = appDataDir()

  init() { restore() }

  func choose(_ url: URL) {
    // (a plain path has no scope to open: simulator tests)
    guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else { lastError = "No access to that folder"; return }
    do {
      let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
      // another folder: the copy kept from the last one must not stand in for this one's files (loadMarkdown)
      if url.standardizedFileURL != folder?.standardizedFileURL { try? FileManager.default.removeItem(at: cacheFile) }
      // …nor the changes still waiting for that one be made in this one's files. With a Mac they go to the Mac, whatever the folder.
      let path = url.resolvingSymlinksInPath().path, last = folder?.resolvingSymlinksInPath().path ?? UserDefaults.standard.string(forKey: "folderPath")
      if let last, last != path, (UserDefaults.standard.string(forKey: "macAddress") ?? "").isEmpty { Outbox.changeFolder(from: last, to: path, dataDir: dataDir) }
      UserDefaults.standard.set(path, forKey: "folderPath")
      UserDefaults.standard.set(data, forKey: key)
      folder = url
      lastError = nil
    } catch { lastError = error.localizedDescription }
  }

  // A new system with no Mac (first launch): the starter kit (web/kit.json, gubernos build-local.mjs) written into an
  // empty folder the owner picked or made in the Files picker; a folder that already has CLAUDE.md is simply used.
  // Never writes into a folder with other files in it, and never over an existing file.
  // a system just made on this iPhone: the first page is #/onboard (how the AI comes, then the setup talk), as the Mac's first run
  static let setupNext = "openSetupNext"
  func createSystem(in url: URL, owner: String) {
    let scoped = url.startAccessingSecurityScopedResource() // false for a plain path (simulator tests); writing then tells
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let fm = FileManager.default
    if fm.fileExists(atPath: url.appendingPathComponent("CLAUDE.md").path) { choose(url); return }
    let inside = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }
    guard inside.isEmpty else { lastError = "“\(url.lastPathComponent)” isn't empty. In the picker, make a new folder (e.g. iCloud Drive → New Folder) and pick it."; return }
    guard let kitURL = Bundle.main.url(forResource: "kit", withExtension: "json", subdirectory: "web"),
          let data = try? Data(contentsOf: kitURL),
          let kit = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let files = kit["files"] as? [String: String], let dirs = kit["dirs"] as? [String] else { lastError = "The starter kit is missing from the app"; return }
    do {
      for d in dirs { try fm.createDirectory(at: url.appendingPathComponent(d, isDirectory: true), withIntermediateDirectories: true) }
      for (rel, text) in files {
        let to = url.appendingPathComponent(rel)
        if fm.fileExists(atPath: to.path) { continue }
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        var body = text
        let name = owner.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if rel == "profile.md", !name.isEmpty { body = body.replacingOccurrences(of: "\nname: Me\n", with: "\nname: \"\(name.replacingOccurrences(of: "\"", with: "'"))\"\n") }
        var err: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: to, options: .forReplacing, error: &err) { u in
          do { try body.write(to: u, atomically: true, encoding: .utf8) } catch { failure = error }
        }
        if let e = err ?? failure { throw e }
      }
    } catch { lastError = "Couldn't create the system: \(error.localizedDescription)"; return }
    UserDefaults.standard.set(true, forKey: Self.setupNext) // the page opens on the setup screen once (WebView.load)
    choose(url)
  }

  func forget() {
    folder?.stopAccessingSecurityScopedResource()
    UserDefaults.standard.removeObject(forKey: key)
    folder = nil
  }

  private func restore() {
    #if DEBUG
    // simulator tests: SIMCTL_CHILD_GUBERNOS_VAULT=/path/to/a/vault/copy xcrun simctl launch … (debug builds only)
    if let p = ProcessInfo.processInfo.environment["GUBERNOS_VAULT"], !p.isEmpty { folder = URL(fileURLWithPath: p, isDirectory: true); return }
    // SIMCTL_CHILD_GUBERNOS_NEW_SYSTEM=/empty/folder: the first launch's "Start a new system" (owner "Test")
    if let p = ProcessInfo.processInfo.environment["GUBERNOS_NEW_SYSTEM"], !p.isEmpty {
      createSystem(in: URL(fileURLWithPath: p, isDirectory: true), owner: "Test")
      if folder == nil { try? (lastError ?? "?").write(toFile: p + "/../new-system-error.txt", atomically: true, encoding: .utf8) }
      return
    }
    #endif
    guard let data = UserDefaults.standard.data(forKey: key) else { return }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
          url.startAccessingSecurityScopedResource() else { return }
    if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
      UserDefaults.standard.set(fresh, forKey: key)
    }
    folder = url
  }

  // Every .md file under the vault (dot folders like .obsidian and .trash skipped) → [relative path: {text, mtime}].
  // Files iCloud has on the phone are read (each with its own coordinated read — coordinating the whole folder made iOS
  // download everything, attachments included, first). Files iCloud keeps only in the cloud are requested, and until
  // they arrive the app's own copy from an earlier read stands in (cache.json in Application Support), so the phone
  // also works with no network. Files gone from the folder (moved, archived) leave the copy too.
  nonisolated static func loadMarkdown(at root: URL, cache cacheURL: URL, waitSeconds: Double = 30) -> (files: [String: [String: Any]], pending: Int) {
    let started = Date()
    var (fresh, missing) = scan(root)
    // AICODE-NOTE: iCloud gets time only on a first open (no copy from an earlier read): 2026-11-10 with the Mac out of
    // reach the app waited here up to 30 s for a few new files before showing anything. With a copy the page opens at
    // once and reloads when the files still coming have arrived (gubernos local/boot.js, op pending).
    let cache = (try? JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL))) as? [String: [String: Any]] ?? [:]
    let deadline = Date().addingTimeInterval(waitSeconds)
    while cache.isEmpty && !missing.isEmpty && Date() < deadline {
      Thread.sleep(forTimeInterval: 1.5)
      (fresh, missing) = scan(root)
    }
    var files = fresh
    for rel in missing { if let old = cache[rel] { files[rel] = old } }
    if let data = try? JSONSerialization.data(withJSONObject: files) { try? data.write(to: cacheURL, options: .atomic) }
    let pending = missing.filter { files[$0] == nil }.count
    AppLog.note("offline load \(files.count) files, \(missing.count) in iCloud, \(pending) pending, \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    return (files, pending)
  }

  // `url`'s path inside `folder` ("10_tasks/x.md"), nil when it's outside. By the text of the paths only.
  // AICODE-NOTE: not standardizedFileURL: it drops "/private" from a path only when the file exists, and the folder picked on
  // an iPhone is /private/var/mobile/… — so every new file looked "outside the folder" and every completed task's move too:
  // they waited in the queue for the Mac, and with no Mac they never reached the owner's files (found 2026-12-28).
  nonisolated static func within(_ folder: URL, _ url: URL) -> String? {
    func plain(_ u: URL) -> [Substring] {
      var out: [Substring] = []
      for part in u.path.split(separator: "/") where part != "." { if part == ".." { _ = out.popLast() } else { out.append(part) } }
      return out.first == "private" ? Array(out.dropFirst()) : out
    }
    let base = plain(folder), path = plain(url)
    guard path.count > base.count, path.starts(with: base) else { return nil }
    return path.dropFirst(base.count).joined(separator: "/")
  }

  // One pass over the folder: the files readable now, and the relative paths of those still in the cloud (requested).
  nonisolated static func scan(_ root: URL) -> (files: [String: [String: Any]], missing: [String]) {
    var files: [String: [String: Any]] = [:]
    var missing: [String] = []
    let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else { return (files, missing) }
    let relative = { (u: URL) in within(root, u) ?? u.lastPathComponent }
    for case let url as URL in walker {
      let name = url.lastPathComponent
      let values = try? url.resourceValues(forKeys: Set(keys))
      if values?.isDirectory == true {
        if name.hasPrefix(".") { walker.skipDescendants() }
        continue
      }
      if name.hasPrefix("."), name.hasSuffix(".md.icloud") { // old-style placeholder: not on the phone yet
        let real = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
        try? FileManager.default.startDownloadingUbiquitousItem(at: real)
        missing.append(relative(real))
        continue
      }
      guard name.hasSuffix(".md"), !name.hasPrefix(".") else { continue }
      if values?.isUbiquitousItem == true, let status = values?.ubiquitousItemDownloadingStatus, status != .current, status != .downloaded {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        missing.append(relative(url))
        continue
      }
      var text: String?
      var coordError: NSError?
      NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in text = try? String(contentsOf: u, encoding: .utf8) }
      guard let text else { missing.append(relative(url)); continue }
      files[relative(url)] = ["text": text, "mtime": (values?.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000]
    }
    return (files, missing)
  }

  // Files changed since `since` (ms) — re-read — and every vault .md path now (cloud-only ones included), so the page
  // can drop files moved or archived elsewhere.
  nonisolated static func refresh(at root: URL, since: Double) -> (files: [String: [String: Any]], paths: [String]) {
    var files: [String: [String: Any]] = [:]
    var paths: [String] = []
    let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else { return (files, paths) }
    let relative = { (u: URL) in within(root, u) ?? u.lastPathComponent }
    for case let url as URL in walker {
      let name = url.lastPathComponent
      let values = try? url.resourceValues(forKeys: Set(keys))
      if values?.isDirectory == true { if name.hasPrefix(".") { walker.skipDescendants() }; continue }
      if name.hasPrefix("."), name.hasSuffix(".md.icloud") {
        let real = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
        try? FileManager.default.startDownloadingUbiquitousItem(at: real)
        paths.append(relative(real)); continue
      }
      guard name.hasSuffix(".md"), !name.hasPrefix(".") else { continue }
      paths.append(relative(url))
      let mtime = (values?.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1000
      guard mtime > since else { continue }
      if values?.isUbiquitousItem == true, let st = values?.ubiquitousItemDownloadingStatus, st != .current, st != .downloaded {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url); continue
      }
      var text: String?
      var coordError: NSError?
      NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in text = try? String(contentsOf: u, encoding: .utf8) }
      if let text { files[relative(url)] = ["text": text, "mtime": mtime] }
    }
    return (files, paths)
  }

  // Move /vault/<from> → /vault/<to> (completing a task archives it), coordinated as a move so iCloud follows it.
  nonisolated static func move(from: String, to: String, vault: URL) throws {
    guard from.hasPrefix("/vault/"), to.hasPrefix("/vault/") else { throw ShellError("can only move inside the vault") }
    let src = vault.appendingPathComponent(String(from.dropFirst("/vault/".count)))
    let dst = vault.appendingPathComponent(String(to.dropFirst("/vault/".count)))
    guard within(vault, src) != nil, within(vault, dst) != nil else { throw ShellError("outside the vault") }
    // a retry of a move that already went through (the first reply got lost) is fine
    if !FileManager.default.fileExists(atPath: src.path), FileManager.default.fileExists(atPath: dst.path) { return }
    guard !FileManager.default.fileExists(atPath: dst.path) else { throw ShellError("\(dst.lastPathComponent) already exists") }
    var coordError: NSError?
    var moveError: Error?
    let c = NSFileCoordinator()
    c.coordinate(writingItemAt: src, options: .forMoving, writingItemAt: dst, options: .forReplacing, error: &coordError) { s, d in
      do {
        try FileManager.default.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: s, to: d)
        c.item(at: s, didMoveTo: d)
      } catch { moveError = error }
    }
    if let e = coordError ?? moveError { throw e }
  }

  // The app's settings etc. (gubernos-data/) → [relative path: text].
  nonisolated static func loadData(at dir: URL) -> [String: String] {
    var out: [String: String] = [:]
    for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
      if let text = try? String(contentsOf: url, encoding: .utf8) { out[url.lastPathComponent] = text }
    }
    return out
  }

  // Write /vault/<rel> (the web app refreshed the file just before changing it) or /data/<rel>. Coordinated, so iCloud
  // and Obsidian see a consistent file; intermediate folders created.
  nonisolated static func write(path: String, text: String, vault: URL?, data: URL, base: Double? = nil) throws {
    let target: URL
    if path.hasPrefix("/vault/"), let vault {
      target = vault.appendingPathComponent(String(path.dropFirst("/vault/".count)))
    } else if path.hasPrefix("/data/") {
      target = data.appendingPathComponent(String(path.dropFirst("/data/".count)))
    } else { throw ShellError("can't write \(path)") }
    guard within(path.hasPrefix("/vault/") ? vault! : data, target) != nil else { throw ShellError("outside the folder: \(path)") }
    // never write over a version the phone hasn't got: iCloud still bringing a newer one, or changed since the page read it
    // (the page then sends the change to the Mac, which merges it — gubernos local/boot.js)
    if path.hasPrefix("/vault/"), FileManager.default.fileExists(atPath: target.path) {
      let v = try? target.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey])
      if v?.isUbiquitousItem == true, let st = v?.ubiquitousItemDownloadingStatus, st != .current {
        try? FileManager.default.startDownloadingUbiquitousItem(at: target)
        throw ShellError("\(target.lastPathComponent) isn't up to date on the phone yet")
      }
      if let base, let m = v?.contentModificationDate, m.timeIntervalSince1970 * 1000 > base + 2000 {
        throw ShellError("\(target.lastPathComponent) changed elsewhere since it was read")
      }
    }
    var coordError: NSError?
    var writeError: Error?
    NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { url in
      do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
      } catch { writeError = error }
    }
    if let e = coordError ?? writeError { throw e }
  }
}

struct ShellError: LocalizedError {
  let message: String
  init(_ m: String) { message = m }
  var errorDescription: String? { message }
}
