import SwiftUI
import Combine
import WidgetKit
import Network
import os

private let log = Logger(subsystem: "app.gubernos", category: "shell") // scripts/sim-test.sh reads these

// Which app to show: the Mac's (online) or the bundled one over the vault (offline). Re-checked whenever the app
// comes to the foreground; the web view reloads only when the mode actually changes. While offline and on screen it
// keeps looking: every 15 s and on any network change (Wi-Fi, cellular, the Tailscale VPN coming up).
@MainActor
final class Shell: ObservableObject {
  enum Mode: Equatable { case checking, online(URL), offline }

  @Published var mode: Mode = .checking { didSet { if mode != oldValue { pageShown = false } } }
  // The loader stays over the web view until its page has loaded (pageShown). Both take the page's own background,
  // remembered from the last time (2026-11-02: the app in its dark theme, iOS in light → a white flash on every launch).
  @Published var pageShown = false
  @Published var pageColor: UIColor? = Shell.savedPageColor()
  var readPageColor: (() -> Void)? // set by the web view: read the page's background again (the app goes to the background)
  var settingsClosed: (() -> Void)? // set by the web view: the page's Settings → This iPhone reads the app's settings again
  @Published var showSettings = false
  @Published var askShareLog = false // the Mac isn't the developer's: ask once whether to share the app's log (AppLog.swift)
  var modeAt = Date() // when the mode last changed: the page's load time in the app's log (WebView.swift)
  @Published var macAddress: String = UserDefaults.standard.string(forKey: "macAddress") ?? "" {
    didSet { UserDefaults.standard.set(macAddress, forKey: "macAddress"); AppGroup.macAddress = macAddress; WidgetCenter.shared.reloadAllTimelines() }
  }
  let vault = VaultStore()
  private var checking = false
  private var bag: AnyCancellable?
  private var retry: Task<Void, Never>?
  private let path = NWPathMonitor()
  var active = false { // the app is on screen (GubernosApp's scenePhase)
    didSet {
      keepLooking()
      guard active != oldValue else { return }
      AppLog.note(active ? "foreground" : "background")
      if !active, case .online(let base) = mode { Task { await AppLog.push(to: base) } } // what happened while it was open
    }
  }

  init() {
    #if DEBUG
    // simulator tests: SIMCTL_CHILD_GUBERNOS_CAPTURE="text" → the Siri / Shortcuts path (QuickCapture) writes one task; the
    // result goes to gubernos-data/capture.txt
    if let text = ProcessInfo.processInfo.environment["GUBERNOS_CAPTURE"], let vault = vault.folder {
      let out = vault.path.isEmpty ? "" : ((try? QuickCapture.add(text, vault: vault, data: vault.path.isEmpty ? vault : self.vault.dataDir)).map { "\($0.id) due=\($0.due ?? "-") reminder=\($0.reminder ?? "-") project=\($0.project ?? "-")" } ?? "failed")
      try? out.write(to: self.vault.dataDir.appendingPathComponent("capture.txt"), atomically: true, encoding: .utf8)
    }
    #endif
    #if DEBUG
    // SIMCTL_CHILD_GUBERNOS_PAIR="gubernos://pair?url=…&token=…": what scanning the Mac's QR code does (simulator tests)
    if let link = ProcessInfo.processInfo.environment["GUBERNOS_PAIR"].flatMap(URL.init(string:)) { DispatchQueue.main.async { self.pair(link) } }
    #endif
    if AppGroup.macAddress != macAddress { AppGroup.macAddress = macAddress; WidgetCenter.shared.reloadAllTimelines() } // the widgets read it (Shared/AppGroup.swift)
    bag = vault.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() } // the folder picked → RootView updates
    path.pathUpdateHandler = { [weak self] _ in Task { @MainActor in if self?.mode == .offline && self?.active == true { self?.resolveMode() } } }
    path.start(queue: .global(qos: .utility))
    AppLog.note("launch \(Bundle.main.shortVersion) (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
    resolveMode()
  }

  // offline and on screen: re-check the Mac every 15 s until it answers
  private func keepLooking() {
    guard active, mode == .offline else { retry?.cancel(); retry = nil; return }
    guard retry == nil else { return }
    retry = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled, let self, self.active, self.mode == .offline else { break }
        self.resolveMode()
      }
    }
  }

  // "rgb(30, 30, 30)" from the page's getComputedStyle(document.body).backgroundColor
  func remember(pageColor css: String) {
    let n = css.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
    guard n.count >= 3, n.count == 3 || n[3] > 0 else { return } // transparent: the page hasn't styled itself yet
    let rgb = Array(n.prefix(3))
    UserDefaults.standard.set(rgb, forKey: "pageColor")
    pageColor = UIColor(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255, alpha: 1)
  }
  private static func savedPageColor() -> UIColor? {
    guard let c = UserDefaults.standard.array(forKey: "pageColor") as? [Double], c.count == 3 else { return nil }
    return UIColor(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1)
  }

  // gubernos://pair?url=…&token=… — the QR code in the Mac's Settings → Your Mac → iPhone and other devices, opened by the iPhone's camera:
  // the Mac's address and its token, then the Mac's app
  @Published var notice: String?
  func pair(_ link: URL) {
    let q = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
    guard let mac = q.first(where: { $0.name == "url" })?.value, let token = q.first(where: { $0.name == "token" })?.value,
          !mac.isEmpty, !token.isEmpty else { notice = "That code didn't work — show it again on the Mac."; return }
    AppGroup.token = token
    macAddress = mac
    mode = .checking // the Mac's page loads again, with the token
    resolveMode()
    notice = "Paired with \(URL(string: mac)?.host ?? mac)"
  }

  func resolveMode() {
    guard !checking else { return }
    checking = true
    Task {
      defer { checking = false }
      Outbox.adoptWidgetQueue(dataDir: vault.dataDir) // check-ins tapped in the widget without the Mac
      // opening the app (or back to it while online): keep trying for a few seconds before showing the offline copy — right
      // after launch the Tailscale VPN may still be coming up, so the first try can fail (2026-11-02: it opened offline,
      // then switched to the Mac 5–10 s later). Already offline: one try (the 15 s loop and network changes repeat it).
      let looked = Date()
      let found = await macReachable(within: mode == .offline ? 0 : 8)
      let next: Mode = found.base.map { .online($0) } ?? .offline
      AppLog.note("looked for the Mac \(Int(Date().timeIntervalSince(looked) * 1000)) ms → \(found.base == nil ? "offline (\(found.why))" : "online")")
      if let base = found.base {
        // the log: the developer's own Mac gets it without asking; anyone else is asked once (RootView)
        if AppLog.sharing == nil { if found.dev { AppLog.sharing = true } else { askShareLog = true } }
        await AppLog.push(to: base)
        // back online: first hand the Mac what was changed offline (Gubernos/Outbox.swift), then show its page
        let sent = await Outbox.flush(to: base, dataDir: vault.dataDir)
        if sent.applied + sent.failed.count + sent.left > 0 { AppLog.note("outbox: \(sent.applied) sent, \(sent.failed.count) failed, \(sent.left) left") }
        await Push.sendToken(base: base); Task.detached { await WatchLink.processNotes() } // watch notes that waited for the Mac
      }
      if next != mode { mode = next; modeAt = Date() }
      log.notice("mode \(next == .offline ? "offline" : "online", privacy: .public) ready=\(self.vault.isReady) mirror=\(self.vault.isMirror)")
      // no folder of its own: refresh the copy the phone runs on offline (Gubernos/Mirror.swift), in the background
      if case .online = next, vault.folder == nil { Task { let changed = await Mirror.pull(); if changed { self.vault.mirrorUpdated() }; log.notice("mirror pulled changed=\(changed)") } }
      keepLooking()
    }
  }

  // The Mac counts as reachable when its /api/pair answers 200: small (not the whole /api/state), and only for this
  // phone's token. A failed connection (or Tailscale's 502 while the server restarts) is tried again every second until
  // `within` seconds have passed; no network at all, or a clear no from the Mac, ends it at once.
  // why: what the last try ended with (the app's log); dev: the Mac is the developer's own (gubernos lib/pair.js)
  private func macReachable(within seconds: Double) async -> (base: URL?, why: String, dev: Bool) {
    var text = macAddress.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return (nil, "no Mac address", false) }
    if !text.contains("://") { text = "https://\(text)" }
    guard let base = URL(string: text) else { return (nil, "bad Mac address", false) }
    let deadline = Date().addingTimeInterval(seconds)
    var why = "", tries = 0
    while true {
      tries += 1
      var req = URLRequest(url: base.appendingPathComponent("api/pair"), timeoutInterval: 4)
      req.addMacToken()
      req.cachePolicy = .reloadIgnoringLocalCacheData
      do {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 { return (base, "", ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["dev"] as? Bool ?? false) }
        why = "HTTP \(code)"
        if [401, 403, 404, 429].contains(code) { return (nil, why, false) } // the Mac answered: not paired, or turned away — no point waiting
      } catch let e as URLError where e.code == .notConnectedToInternet {
        return (nil, "no network", false)
      } catch let e as URLError {
        why = "no answer: \(e.code.rawValue)"
      } catch { why = "no answer" }
      if Date() >= deadline { return (nil, "\(why), \(tries) tries", false) }
      try? await Task.sleep(for: .seconds(1))
    }
  }
}
