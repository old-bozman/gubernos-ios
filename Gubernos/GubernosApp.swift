// Gubernos for iPhone: a native shell around the Gubernos web app (gubernos).
// Online — the Mac answers at its address (Tailscale): the shell shows the Mac's app, exactly like the home-screen web app.
// Offline — the shell shows the copy of the app bundled inside (web/local.html) over the vault folder in iCloud that the
// owner picked, or else over the copy of the vault the Mac handed over (Gubernos/Mirror.swift); reading works fully,
// changes wait for the Mac (see gubernos local/boot.js).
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
            shell.readPageColor?() // the theme may have changed: the next launch's loader takes it
            AgentWatch.schedule() // "agent finished" while the app is closed (Gubernos/AgentWatch.swift)
            WidgetCenter.shared.reloadTimelines(ofKind: "Habits") // habits checked in the app show in the widget
          }
        }
        .onOpenURL { url in // gubernos://add (widget, Control Center button) → quick add; gubernos://protocol → Protocol, gubernos://weekly → Weekly review
          if url.scheme == "gubernos", url.host == "pair" { shell.pair(url); return } // the QR code on the Mac
          guard url.scheme == "gubernos" else { return }
          // gubernos://protocol: the Protocol widget; gubernos://weekly: the App Store event "Three weekly reviews"
          let hash = ["add": "#/add", "protocol": "#/day", "weekly": "#/weekly"][url.host ?? ""] ?? "#/today"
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
        LoaderView(caption: "Looking for your Mac…")
      case .online(let url):
        WebView(start: .remote(url)).ignoresSafeArea()
        if !shell.pageShown { LoaderView().transition(.opacity) }
      case .offline:
        if shell.vault.isReady {
          // another folder picked in Settings: a new page over it (the old one kept showing the last folder's tasks)
          WebView(start: .bundled).ignoresSafeArea().id(shell.vault.offlineFolder)
            .onChange(of: shell.vault.offlineFolder) { shell.pageShown = false }
          if !shell.pageShown { LoaderView().transition(.opacity) }
        } else { SetupView() }
      }
    }
    .sheet(isPresented: $shell.showSettings, onDismiss: { shell.settingsClosed?() }) { SettingsView() }
    .alert(shell.notice ?? "", isPresented: Binding(get: { shell.notice != nil }, set: { if !$0 { shell.notice = nil } })) { Button("OK") {} }
    // asked once, on a Mac that isn't the developer's (Gubernos/AppLog.swift); Settings → This iPhone changes it later
    .alert("Share the app’s log?", isPresented: $shell.askShareLog) {
      Button("Share") { AppLog.sharing = true; if case .online(let base) = shell.mode { Task { await AppLog.push(to: base) } } }
      Button("Not now", role: .cancel) { AppLog.sharing = false }
    } message: {
      Text("It helps fix problems on this iPhone: how long the app looked for your Mac, load times and errors — never your tasks. It goes to your Mac and, with bug reports you send, to the developer. Settings → This iPhone turns it off.")
    }
  }
}

// While the app looks for the Mac and its page loads: the app's mark and a spinner on the page's own background (the
// web app's theme, Shell.pageColor; the first launch: the system's). The caption shows only if it takes a while.
struct LoaderView: View {
  @EnvironmentObject var shell: Shell
  @Environment(\.colorScheme) private var scheme
  var caption: String? = nil
  @State private var slow = false

  var body: some View {
    let dark = shell.pageColor.map { c in var w: CGFloat = 0; c.getWhite(&w, alpha: nil); return w < 0.5 } ?? (scheme == .dark)
    ZStack {
      Color(shell.pageColor ?? .systemBackground).ignoresSafeArea()
      VStack(spacing: 22) {
        Image("Mark").resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        ProgressView().tint(dark ? .white : .gray)
        Text(caption ?? " ").font(.footnote).foregroundStyle(dark ? Color.white.opacity(0.6) : Color.secondary).opacity(slow && caption != nil ? 1 : 0)
      }
    }
    .environment(\.colorScheme, dark ? .dark : .light)
    .task { try? await Task.sleep(for: .seconds(1.5)); withAnimation { slow = true } }
  }
}
