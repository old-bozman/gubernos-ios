import Foundation
import Speech
import UIKit
import WatchConnectivity
import os

private let log = Logger(subsystem: "app.gubernos", category: "watch")

// The watch app (GubernosWatch) talks to the Mac through this app: the watch can't reach the Mac's Tailscale address itself.
// - Voice notes: the watch records and hands over the audio (transferFile, delivered even if this app isn't running);
//   it's kept in gubernos-data/watch-notes/ until it's an inbox item: Whisper on the Mac (POST /api/voice), then
//   POST /api/items {source: watch, suggestion: note}. Without the Mac the iPhone recognizes it itself and the item waits
//   in the outbox; if that fails too, the audio waits for the Mac. The text goes back to the watch.
// - Requests: {op: "day"} → today's habits and timers; {op: "api", method, url, body} → the Mac, or the outbox.
final class WatchLink: NSObject, WCSessionDelegate {
  static let shared = WatchLink()
  static let notesDir: URL = {
    let d = Mac.dataDir.appendingPathComponent("watch-notes", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }()

  func activate() {
    guard WCSession.isSupported() else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    log.info("activated \(state.rawValue) paired=\(session.isPaired) watchApp=\(session.isWatchAppInstalled) error=\(String(describing: error), privacy: .public)")
  }
  func sessionDidBecomeInactive(_ session: WCSession) {}
  func sessionDidDeactivate(_ session: WCSession) { session.activate() } // another watch was paired

  func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
    let done = Self.keepAwake()
    // a change: taken at once (the Mac or the outbox next). Answering only after the Mac could take longer than the
    // watch waits, and the watch then queued it again (each one reached the Mac twice)
    if message["op"] as? String == "api" { replyHandler(["ok": true]); Task { _ = await Self.handle(message); done() }; return }
    Task { replyHandler(await Self.handle(message)); done() }
  }
  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    let done = Self.keepAwake()
    Task { _ = await Self.handle(message); done() }
  }
  // queued on the watch while the phone was away: delivered in order
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    let done = Self.keepAwake()
    Task { _ = await Self.handle(userInfo); done() }
  }
  // a voice note: the file is gone once this returns, so it's moved first
  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    log.info("a note file from the watch")
    let id = (file.metadata?["id"] as? String) ?? UUID().uuidString
    let at = (file.metadata?["at"] as? Double) ?? Date().timeIntervalSince1970
    let dest = Self.notesDir.appendingPathComponent("\(id).m4a")
    try? FileManager.default.removeItem(at: dest)
    guard (try? FileManager.default.moveItem(at: file.fileURL, to: dest)) != nil else { return }
    try? JSONSerialization.data(withJSONObject: ["id": id, "at": at]).write(to: dest.deletingPathExtension().appendingPathExtension("json"))
    let done = Self.keepAwake()
    Task { await Self.processNotes(); done() }
  }

  // a little background time for the round trip to the Mac (the app may have been woken just for this)
  private static func keepAwake() -> () -> Void {
    var id = UIBackgroundTaskIdentifier.invalid
    DispatchQueue.main.async { id = UIApplication.shared.beginBackgroundTask(withName: "watch") { UIApplication.shared.endBackgroundTask(id) } }
    return { DispatchQueue.main.async { if id != .invalid { UIApplication.shared.endBackgroundTask(id) } } }
  }

  static func handle(_ m: [String: Any]) async -> [String: Any] {
    log.info("from the watch: \(m["op"] as? String ?? "?", privacy: .public) \(m["url"] as? String ?? "", privacy: .public)")
    switch m["op"] as? String {
    case "day":
      guard let day = await Mac.call("GET", "/api/day", timeout: 6), day.code == 200 else { return ["error": Mac.base() == nil ? "Set your Mac's address in the iPhone app" : "Can't reach your Mac"] }
      let timers = await Mac.call("GET", "/api/timers", timeout: 6)
      await Health.shared.logMindful() // the watch's mindfulness timers → Apple Health
      return ["day": day.data, "timers": timers?.code == 200 ? timers!.data : Data("{\"timers\":[]}".utf8)]
    case "api":
      guard let method = m["method"] as? String, let url = m["url"] as? String else { return ["error": "bad request"] }
      let body = (m["body"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
      let at = (m["at"] as? Double).map { Date(timeIntervalSince1970: $0) }
      switch await Mac.send(method, url, body, at: at, why: "from the watch") {
      case .sent: return ["ok": true]
      case .queued: return ["ok": true, "queued": true]
      case .refused(let code, let msg): return ["ok": false, "code": code, "error": msg]
      }
    case "notes": await processNotes(); return ["ok": true] // "try again": e.g. the Mac is back
    default: return ["ok": true]
    }
  }

  // ---------- voice notes ----------
  @MainActor private static var busy = false

  static func processNotes() async {
    guard await MainActor.run(body: { () -> Bool in if busy { return false }; busy = true; return true }) else { return }
    defer { Task { @MainActor in busy = false } }
    let files = ((try? FileManager.default.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil)) ?? [])
      .filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    for audio in files {
      let meta = audio.deletingPathExtension().appendingPathExtension("json")
      let info = (try? Data(contentsOf: meta)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      let id = info["id"] as? String ?? audio.deletingPathExtension().lastPathComponent
      let at = Date(timeIntervalSince1970: info["at"] as? Double ?? Date().timeIntervalSince1970)
      guard let result = await note(audio, at: at) else { continue } // nothing worked: the audio waits for the Mac
      try? FileManager.default.removeItem(at: audio); try? FileManager.default.removeItem(at: meta)
      log.info("note \(id, privacy: .public) → \(result.state, privacy: .public)")
      tellWatch(["op": "note", "id": id, "text": result.text, "state": result.state])
    }
  }

  // → (text, "saved" | "queued" | "empty"); nil = try later
  private static func note(_ audio: URL, at: Date) async -> (text: String, state: String)? {
    guard let data = try? Data(contentsOf: audio), data.count > 1000 else { return ("", "empty") }
    // the Mac: Whisper (better with mixed Russian / English), then the inbox item
    if let r = await Mac.call("POST", "/api/voice", body: data, type: "audio/mp4", timeout: 90), r.code == 200,
       let text = ((try? JSONSerialization.jsonObject(with: r.data) as? [String: Any])?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
      if text.isEmpty { return ("", "empty") }
      switch await Mac.send("POST", "/api/items", ["text": text, "source": "watch", "suggestion": "note"], at: at, why: "a watch note") {
      case .sent: return (text, "saved")
      case .queued: return (text, "queued")
      case .refused: return nil
      }
    }
    // no Mac: the iPhone's own recognition; the item waits in the outbox
    guard let text = await recognize(audio), !text.isEmpty else { return nil }
    Mac.queue(["method": "POST", "url": "/api/items", "body": String(data: (try? JSONSerialization.data(withJSONObject: ["text": text, "source": "watch", "suggestion": "note"])) ?? Data(), encoding: .utf8) ?? "{}",
               "at": ISO8601DateFormatter().string(from: at), "why": "a watch note recorded without the Mac (recognized on the iPhone)"])
    return (text, "queued")
  }

  private static func recognize(_ audio: URL) async -> String? {
    guard SFSpeechRecognizer.authorizationStatus() == .authorized,
          let rec = SFSpeechRecognizer(locale: Locale(identifier: await MainActor.run { Speech.language })), rec.isAvailable else { return nil }
    let req = SFSpeechURLRecognitionRequest(url: audio)
    req.addsPunctuation = true
    if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
    return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
      var resumed = false
      rec.recognitionTask(with: req) { result, error in
        guard !resumed else { return }
        if let result, result.isFinal { resumed = true; c.resume(returning: result.bestTranscription.formattedString) }
        else if error != nil { resumed = true; c.resume(returning: nil) }
      }
    }
  }

  static func tellWatch(_ info: [String: Any]) {
    let s = WCSession.default
    guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
    if s.isReachable { s.sendMessage(info, replyHandler: nil) { _ in s.transferUserInfo(info) } } else { s.transferUserInfo(info) }
  }
}
