// Gubernos on the watch: voice notes to the inbox (the main thing: the complication, the Action button or opening the app
// starts recording), today's protocol (check-ins; its own complication) and countdowns for habits measured in minutes. Everything goes through the iPhone app to the Mac
// (Link.swift); notification buttons (Done, Snooze, Accept, Reply…) come from the iPhone app's notifications.
import SwiftUI
import UserNotifications
import WatchKit

@main
struct GubernosWatchApp: App {
  @WKApplicationDelegateAdaptor(Delegate.self) private var delegate
  @StateObject private var store = Store.shared

  var body: some Scene {
    WindowGroup {
      HomeView()
        .environmentObject(store)
        .onOpenURL { url in // the complications: gubernoswatch://record, gubernoswatch://protocol
          guard url.scheme == "gubernoswatch" else { return }
          store.urlAt = Date(); store.urlHost = url.host
          if url.host == "record" { store.recordNow = true }
          if url.host == "protocol" { store.recordNow = false; store.showProtocol = true }
        }
    }
  }
}

final class Delegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
  func applicationDidFinishLaunching() {
    Link.shared.activate()
    UNUserNotificationCenter.current().delegate = self
    Task { @MainActor in Store.shared.autoRecord() }
    #if DEBUG
    // simulator tests: SIMCTL_CHILD_GUBERNOS_TEST_NOTE=<an .m4a in the app's Documents> goes as a voice note; SIMCTL_CHILD_GUBERNOS_TEST_TIMER=<slug>:<minutes>
    // starts that habit's timer once today's habits are in
    let env = ProcessInfo.processInfo.environment
    if let path = env["GUBERNOS_TEST_NOTE"] {
      let id = Store.newId("v"), dest = Recorder.dir.appendingPathComponent("\(id).m4a")
      try? FileManager.default.copyItem(at: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(path), to: dest)
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Task { @MainActor in Store.shared.noteSent(id: id, at: Date()); Link.shared.sendNote(dest, id: id, at: Date()) } }
    }
    if env["GUBERNOS_TEST_PROTOCOL"] != nil { Task { @MainActor in Store.shared.urlAt = Date(); Store.shared.showProtocol = true } }
    if let t = env["GUBERNOS_TEST_TIMER"]?.split(separator: ":"), t.count == 2, let m = Int(t[1]) {
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(3))
        await Store.shared.loadDay()
        if let h = Store.shared.habits.first(where: { $0.slug == t[0] }) { Store.shared.showTimer = Store.shared.start(h, minutes: m).id }
      }
    }
    #endif
  }
  // back after a while (not just the wrist raised again): record, if that's the setting
  private var away: Date?
  func applicationWillResignActive() { away = Date() }
  func applicationDidBecomeActive() {
    defer { away = nil }
    let gone = away.map { Date().timeIntervalSince($0) } ?? 0
    Task { @MainActor in
      Store.shared.newDay()
      if gone > 600 { Store.shared.startOver() }
      await Store.shared.loadDay()
    }
    guard gone > 180 else { return }
    Task { @MainActor in Store.shared.autoRecord() }
  }
  // a timer's end while the app is open: show it and tap the wrist
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    await MainActor.run { WKInterfaceDevice.current().play(.success) }
    return [.banner, .sound]
  }
}
