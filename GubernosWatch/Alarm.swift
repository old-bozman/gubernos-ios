import WatchKit

// A timer's end you can't miss, and that stops by itself: ~3.5 s of strong taps. A smart-alarm session can't be ended
// from the background (it taps until Stop), so this is a mindfulness extended runtime session (WKBackgroundModes:
// mindfulness): it keeps the app running from the start of the countdown, for up to an hour, so at the end the app taps
// the wrist itself and ends the session. watchOS allows one session at a time, so it is for the earliest running timer,
// and it can only start with the app open (starting a timer, or opening the app while one runs). A timer longer than
// the session has the local notification only (Store.ring), as does one the session didn't cover.
@MainActor
final class Alarm: NSObject, WKExtendedRuntimeSessionDelegate {
  static let shared = Alarm()
  private var session: WKExtendedRuntimeSession?
  private var forId: String?
  private var ring: Task<Void, Never>?

  // the earliest of these that ends in the future; nil / none = no session
  func schedule(_ running: [Store.Clock]) {
    let next = running.filter { $0.end.timeIntervalSinceNow > 2 }.min { $0.end < $1.end }
    if let next, next.id == forId, let s = session, s.state == .running || s.state == .notStarted { return }
    stop()
    guard let next, next.end.timeIntervalSinceNow < 3540, WKApplication.shared().applicationState == .active else { return }
    let s = WKExtendedRuntimeSession()
    s.delegate = self
    s.start()
    session = s; forId = next.id
    ring = Task { [end = next.end] in
      try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
      guard !Task.isCancelled else { return }
      await self.buzz()
    }
    wlog.info("alarm for \(next.id, privacy: .public) at \(next.end, privacy: .public)")
  }

  private func buzz() async {
    let device = WKInterfaceDevice.current()
    for i in 0..<6 {
      device.play(i % 2 == 0 ? .notification : .retry)
      try? await Task.sleep(for: .milliseconds(600))
    }
    stop()
    schedule(Store.shared.running) // the next timer, if the app is open
  }

  private func stop() {
    ring?.cancel(); ring = nil
    session?.invalidate(); session = nil; forId = nil
  }

  nonisolated func extendedRuntimeSessionDidStart(_ s: WKExtendedRuntimeSession) {}
  nonisolated func extendedRuntimeSessionWillExpire(_ s: WKExtendedRuntimeSession) {} // the hour is up: the notification is left
  nonisolated func extendedRuntimeSession(_ s: WKExtendedRuntimeSession, didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason, error: Error?) {
    if let error { wlog.error("alarm: \(reason.rawValue) \(error.localizedDescription, privacy: .public)") }
    Task { @MainActor in
      guard self.session === s else { return }
      self.ring?.cancel(); self.ring = nil
      self.session = nil; self.forId = nil
    }
  }
}
