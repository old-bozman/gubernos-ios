import Foundation
import WatchConnectivity
import os

let wlog = Logger(subsystem: "app.gubernos", category: "watch")

// The watch ↔ the iPhone app (Gubernos/WatchLink.swift there), which talks to the Mac: the watch can't reach the Mac's
// Tailscale address. Voice notes go as files (transferFile: queued until the phone is near, never lost); requests go as
// a message when the phone answers, else queued (transferUserInfo, delivered in order). A message wakes the iPhone app,
// so a note is followed by one: queued files then reach it at once.
final class Link: NSObject, WCSessionDelegate {
  static let shared = Link()
  private var session: WCSession { WCSession.default }

  func activate() {
    guard WCSession.isSupported() else { return }
    session.delegate = self
    session.activate()
  }
  var reachable: Bool { session.activationState == .activated && session.isReachable }

  // a request with an answer (today's habits); nil = the phone didn't answer
  func ask(_ msg: [String: Any], timeout: TimeInterval = 12) async -> [String: Any]? {
    wlog.info("ask \(msg["op"] as? String ?? "?", privacy: .public) state=\(self.session.activationState.rawValue) reachable=\(self.session.isReachable)")
    guard reachable else { return nil }
    return await withCheckedContinuation { (c: CheckedContinuation<[String: Any]?, Never>) in
      let once = Once(c)
      session.sendMessage(msg, replyHandler: { once.resume($0) }, errorHandler: { _ in once.resume(nil) })
      DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
    }
  }

  // a change for the Mac (check-in, timer, note text): now if the phone answers, else queued; "at" = when it was made
  func api(_ method: String, _ url: String, _ body: [String: Any]) {
    let json = (try? JSONSerialization.data(withJSONObject: body)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    let msg: [String: Any] = ["op": "api", "method": method, "url": url, "body": json, "at": Date().timeIntervalSince1970]
    wlog.info("api \(method, privacy: .public) \(url, privacy: .public) state=\(self.session.activationState.rawValue) reachable=\(self.session.isReachable)")
    guard session.activationState == .activated else { return }
    if session.isReachable {
      session.sendMessage(msg, replyHandler: { _ in }, errorHandler: { [session] _ in session.transferUserInfo(msg) })
    } else {
      session.transferUserInfo(msg)
    }
  }

  func sendNote(_ file: URL, id: String, at: Date) {
    wlog.info("note \(id, privacy: .public) state=\(self.session.activationState.rawValue) exists=\(FileManager.default.fileExists(atPath: file.path))")
    guard session.activationState == .activated else { return }
    session.transferFile(file, metadata: ["id": id, "at": at.timeIntervalSince1970])
    nudge()
  }
  // wakes the iPhone app so queued notes reach it (and the Mac) now
  func nudge() {
    guard reachable else { return }
    session.sendMessage(["op": "notes"], replyHandler: { _ in }, errorHandler: { _ in })
  }
  var notesWaiting: Int { session.outstandingFileTransfers.count }

  // ---------- WCSessionDelegate ----------
  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    if state == .activated, !session.outstandingFileTransfers.isEmpty { nudge() }
  }
  func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
    wlog.info("note delivered error=\(String(describing: error), privacy: .public)")
    guard error == nil else { return }
    try? FileManager.default.removeItem(at: fileTransfer.file.fileURL) // the phone has it now
    let id = fileTransfer.file.metadata?["id"] as? String
    Task { @MainActor in if let id { Store.shared.noteDelivered(id) } }
  }
  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { receive(userInfo) }
  func sessionReachabilityDidChange(_ session: WCSession) {
    if session.isReachable { Task { @MainActor in await Store.shared.loadDay() } }
  }

  // the phone's answer about a note: its text (or nothing heard)
  private func receive(_ m: [String: Any]) {
    guard m["op"] as? String == "note", let id = m["id"] as? String else { return }
    let text = m["text"] as? String ?? "", state = m["state"] as? String ?? "saved"
    Task { @MainActor in Store.shared.noteResult(id, text: text, state: state) }
  }
}

// a continuation resumed once (the reply or the timeout, whichever comes first)
private final class Once: @unchecked Sendable {
  private var c: CheckedContinuation<[String: Any]?, Never>?
  private let lock = NSLock()
  init(_ c: CheckedContinuation<[String: Any]?, Never>) { self.c = c }
  func resume(_ v: [String: Any]?) {
    lock.lock(); let k = c; c = nil; lock.unlock()
    k?.resume(returning: v)
  }
}
