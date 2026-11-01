// Gubernos for iPhone: a native shell around the Gubernos web app (gubernos).
// Online — the Mac answers at its address (Tailscale): the shell shows the Mac's app, exactly like the home-screen web app.
// Offline — the shell shows the copy of the app bundled inside (web/local.html) over the vault folder in iCloud that the
// owner picked; reading works fully, saving is limited to new tasks and notes (see gubernos local/shims/fs.js).
import SwiftUI
import UserNotifications
import WidgetKit

@main
struct GubernosApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate // APNs (Gubernos/Push.swift)
  @StateObject private var shell = Shell()
  @Environment(\.scenePhase) private var phase

  init() {
    UNUserNotificationCenter.current().delegate = Reminders.shared
    AgentWatch.register()
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environmentObject(shell)
        .onChange(of: phase) { _, now in
          shell.active = now == .active
          if now == .active {
            shell.resolveMode(); Task { await AgentWatch.check(ring: false) }
            // a widget left on "set the Mac's address" or "can't reach your Mac" waits for a reload: give it one
            WidgetCenter.shared.reloadTimelines(ofKind: "Habits")
          }
          if now == .background {
            AgentWatch.schedule() // "agent finished" while the app is closed (Gubernos/AgentWatch.swift)
            WidgetCenter.shared.reloadTimelines(ofKind: "Habits") // habits checked in the app show in the widget
          }
        }
        .onOpenURL { url in // gubernos://add (widget, Control Center button) → quick add; gubernos://protocol → Protocol
          if url.scheme == "gubernos", url.host == "pair" { shell.pair(url); return } // the QR code on the Mac
          guard url.scheme == "gubernos" else { return }
          let hash = url.host == "add" ? "#/add" : url.host == "protocol" ? "#/day" : "#/today" // gubernos://protocol: the Protocol widget
          if let open = Reminders.shared.openHash { open(hash) } else { Reminders.shared.queueHash(hash) }
        }
    }
  }
}

struct RootView: View {
  @EnvironmentObject var shell: Shell

  var body: some View {
    ZStack {
      switch shell.mode {
      case .checking:
        ProgressView("Looking for your Mac…")
      case .online(let url):
        WebView(start: .remote(url)).ignoresSafeArea()
      case .offline:
        if shell.vault.isReady { WebView(start: .bundled).ignoresSafeArea() } else { SetupView() }
      }
    }
    .sheet(isPresented: $shell.showSettings) { SettingsView() }
    .alert(shell.notice ?? "", isPresented: Binding(get: { shell.notice != nil }, set: { if !$0 { shell.notice = nil } })) { Button("OK") {} }
  }
}
