import SwiftUI
import WebKit
import StoreKit
import WidgetKit
import UniformTypeIdentifiers

// The web app in a WKWebView. Bundled pages are served from the app's web/ folder under app://local/ (a real origin,
// so ES modules and the import map work). The page talks to the shell through window.webkit.messageHandlers.gubernos
// (postMessage → a Promise with the reply): load (offline: the vault's files), write (offline: a new file),
// native / setNative (the app's own settings for the page's Settings → This iPhone), settings (the sheet for the Mac's
// address and the files folder; works on the Mac's page too).
struct WebView: UIViewRepresentable {
  enum Start: Equatable { case remote(URL), bundled }
  let start: Start
  @EnvironmentObject var shell: Shell

  func makeCoordinator() -> Bridge { Bridge(shell: shell) }

  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(BundleScheme(), forURLScheme: "app")
    config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "gubernos")
    config.userContentController.addUserScript(WKUserScript(source: "window.gubernosNative = { platform: 'ios', version: '\(Bundle.main.shortVersion)', speech: true, settings: true, claude: \(Claude.offered) };",
                                                            injectionTime: .atDocumentStart, forMainFrameOnly: true))
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    let web = WKWebView(frame: .zero, configuration: config)
    web.scrollView.contentInsetAdjustmentBehavior = .never // the page handles safe areas (viewport-fit=cover)
    web.scrollView.bounces = false // only the page's panes scroll; a bouncing outer view latched the next swipes (list "stuck")
    web.allowsBackForwardNavigationGestures = false
    web.uiDelegate = context.coordinator
    web.navigationDelegate = context.coordinator
    web.isInspectable = true // Safari → Develop → this iPhone, for debugging
    // the page's own background until it paints (not white): RootView's loader covers it meanwhile
    let bg = shell.pageColor ?? .systemBackground
    web.isOpaque = false
    web.backgroundColor = bg
    web.scrollView.backgroundColor = bg
    web.underPageBackgroundColor = bg
    shell.readPageColor = { [weak web, weak bridge = context.coordinator] in if let web { bridge?.readPageColor(web) } }
    shell.settingsClosed = { [weak web] in web?.evaluateJavaScript("window.gubernosNativeChanged && window.gubernosNativeChanged()") }
    context.coordinator.web = web
    Speech.shared.send = { [weak web] msg in // heard text → the offline page (gubernos app.js, device voice)
      guard let data = try? JSONSerialization.data(withJSONObject: msg), let json = String(data: data, encoding: .utf8) else { return }
      web?.evaluateJavaScript("window.gubernosSpeech && window.gubernosSpeech(\(json))")
    }
    Outbox.changed = { [weak web] in web?.evaluateJavaScript("window.gubernosQueueChanged && window.gubernosQueueChanged()") }
    Reminders.shared.openTask = { [weak web] id in // a tapped reminder → that task
      guard id.range(of: #"^[\w.-]+$"#, options: .regularExpression) != nil else { return }
      web?.evaluateJavaScript("location.hash = '#/task/\(id)'")
    }
    Reminders.shared.openHash = { [weak web] hash in // a tapped check-in → its screen (#/plan, #/plan/evening, …)
      guard hash.range(of: #"^#/[\w/.-]*$"#, options: .regularExpression) != nil else { return }
      web?.evaluateJavaScript("location.hash = '\(hash)'")
    }
    load(web); context.coordinator.loaded = start // or updateUIView, right after, loaded the page a second time
    return web
  }

  func updateUIView(_ web: WKWebView, context: Context) {
    if context.coordinator.loaded != start { load(web); context.coordinator.loaded = start }
  }

  private func load(_ web: WKWebView) {
    switch start {
    case .remote(let url): // the pairing token as the cookie the Mac's page expects (gubernos lib/pair.js), then the page
      guard !AppGroup.token.isEmpty, let host = url.host, let cookie = HTTPCookie(properties: [.domain: host, .path: "/", .name: "gubernos_token",
        .value: AppGroup.token, .secure: url.scheme == "https" ? "TRUE" : "FALSE", .expires: Date().addingTimeInterval(3650 * 86400)]) else { web.load(URLRequest(url: url)); return }
      web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { web.load(URLRequest(url: url)) }
    case .bundled:
      // a new system (VaultStore.createSystem) opens on the setup screen: no key yet → the three ways to get AI, said up front
      let setup = UserDefaults.standard.bool(forKey: VaultStore.setupNext)
      UserDefaults.standard.removeObject(forKey: VaultStore.setupNext)
      web.load(URLRequest(url: URL(string: "app://local/local.html#/\(setup ? "onboard" : "today")")!))
    }
  }
}

// Messages from the page, and the delegates (mic permission for voice on the Mac's page, links that leave the app).
final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKUIDelegate, WKNavigationDelegate {
  let shell: Shell
  weak var web: WKWebView?
  var loaded: WebView.Start?
  init(shell: Shell) { self.shell = shell }

  @MainActor
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
    guard let body = message.body as? [String: Any], let op = body["op"] as? String else { return (nil, "bad message") }
    let vault = shell.vault.offlineFolder, data = shell.vault.dataDir
    // the copy from the Mac (Gubernos/Mirror.swift) is the Mac's to write: a change made offline waits in the outbox
    let mirrorOnly = shell.vault.isMirror ? "kept for the Mac: this is its copy" : nil
    switch op {
    case "load":
      guard let vault else { return (nil, "no vault folder chosen") }
      let cache = shell.vault.cacheFile
      let (files, pending) = await Task.detached { VaultStore.loadMarkdown(at: vault, cache: cache) }.value
      let settings = await Task.detached { VaultStore.loadData(at: data) }.value
      return (["vault": files, "data": settings, "config": NSNull(), "pending": pending, "mirror": shell.vault.isMirror], nil)
    case "write":
      guard let path = body["path"] as? String, let text = body["text"] as? String else { return (nil, "bad write") }
      let base = body["base"] as? Double // the mtime (ms) of the version the page edited
      if let mirrorOnly, path.hasPrefix("/vault/") { return (nil, mirrorOnly) }
      do { try await Task.detached { try VaultStore.write(path: path, text: text, vault: vault, data: data, base: base) }.value; return (["ok": true], nil) }
      catch { return (nil, error.localizedDescription) }
    case "queue": // a change that waits for the Mac (Outbox.swift; gubernos local/boot.js)
      Outbox.add(body["items"] as? [[String: Any]] ?? [], dataDir: data)
      return (["ok": true], nil)
    case "queued":
      return (Outbox.read(data), nil)
    case "settleQueue": // the phone alone: these are in the files now, but for `keep`
      guard let count = (body["count"] as? NSNumber)?.intValue, let keep = body["keep"] as? [[String: Any]] else { return (nil, "bad settleQueue") }
      Outbox.settle(count, keep: keep, dataDir: data)
      return (["ok": true], nil)
    case "refresh": // files changed elsewhere since the page last looked
      guard let vault else { return (nil, "no vault folder chosen") }
      let since = (body["since"] as? Double) ?? 0
      let (files, paths) = await Task.detached { VaultStore.refresh(at: vault, since: since) }.value
      return (["files": files, "paths": paths], nil)
    case "move":
      if let mirrorOnly { return (nil, mirrorOnly) }
      guard let vault, let from = body["from"] as? String, let to = body["to"] as? String else { return (nil, "bad move") }
      do { try await Task.detached { try VaultStore.move(from: from, to: to, vault: vault) }.value; return (["ok": true], nil) }
      catch { return (nil, error.localizedDescription) }
    case "pending": // how many vault files are still only in iCloud (the page reloads when they have arrived)
      guard let vault else { return (0, nil) }
      let missing = await Task.detached { VaultStore.scan(vault).missing.count }.value
      return (missing, nil)
    case "reminders": // the open tasks' future reminders → local notifications
      let items = body["items"] as? [[String: Any]] ?? []
      let checkins = body["checkins"] as? [[String: Any]] ?? []
      return (await Reminders.shared.schedule(items, checkins: checkins, badge: body["badge"] as? Int), nil)
    case "haptic": // "Commit to these wins" and other moments worth feeling
      let kind = body["kind"] as? String
      switch kind {
      case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
      case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
      default: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
      }
      return (["ok": true], nil)
    case "review": // a won day: Apple's rating sheet (Apple decides whether it shows; at most 3 times a year)
      if let scene = web?.window?.windowScene ?? UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene {
        AppStore.requestReview(in: scene)
      }
      return (["ok": true], nil)
    case "listen": // voice without the Mac: recognize on the phone, text streams back via window.gubernosSpeech
      do { try await Speech.shared.start(free: body["free"] as? Bool ?? true); return (["ok": true, "lang": Speech.language], nil) }
      catch { return (nil, error.localizedDescription) }
    case "listenMode": // a short tap after a hold began: hands-free from now on
      Speech.shared.setHandsFree(body["free"] as? Bool ?? true)
      return (["ok": true], nil)
    case "listenStop":
      Speech.shared.stop()
      return (["ok": true], nil)
    case "listenCancel":
      Speech.shared.cancel()
      return (["ok": true], nil)
    case "health": // Apple Health for the habits that take it (Gubernos/Health.swift): {date: {metric: value}}
      let dates = body["dates"] as? [String] ?? [], metrics = body["metrics"] as? [String] ?? []
      do { return (try await Health.shared.read(dates: dates, metrics: metrics), nil) }
      catch { return (nil, error.localizedDescription) }
    case "counts": // Today / Inbox for the widgets (Shared/AppGroup.swift), sent by the page when they change
      let n = { (k: String) in (body[k] as? NSNumber)?.intValue ?? 0 }
      AppGroup.counts = AppGroup.Counts(today: n("today"), inbox: n("inbox"), overdue: n("overdue"), at: Date())
      WidgetCenter.shared.reloadTimelines(ofKind: "Add")
      return (["ok": true], nil)
    case "log": // the page's errors and load times → the app's log (gubernos app.js phoneLog; Gubernos/AppLog.swift)
      if let text = body["text"] as? String { AppLog.note("page: \(text)") }
      return (["ok": true], nil)
    case "pushLog": // before a bug report: the Mac gets the latest log, so the report carries it (when shared)
      if case .online(let base) = shell.mode { await AppLog.push(to: base) }
      return (["ok": AppLog.sharing == true], nil)
    case "native": // Settings → This iPhone (gubernos app.js nativeSettingsHtml)
      return (nativeSettings(), nil)
    case "setNative":
      guard let key = body["key"] as? String else { return (nil, "bad setNative") }
      switch key {
      case "reminders": Reminders.enabled = body["value"] as? Bool ?? true
      case "checkins": Reminders.checkins = body["value"] as? Bool ?? true
      case "agents": AgentWatch.enabled = body["value"] as? Bool ?? true
      case "shareLog":
        AppLog.sharing = body["value"] as? Bool ?? false
        if AppLog.sharing == true, case .online(let base) = shell.mode { Task { await AppLog.push(to: base) } }
      case "language": if let l = body["value"] as? String, !l.isEmpty { Speech.language = l }
      default: return (nil, "unknown setting \(key)")
      }
      return (nativeSettings(), nil)
    case "claude": // the Claude API with the key from this iPhone's Keychain (Gubernos/Claude.swift); body and reply are JSON text
      guard Claude.offered, let req = body["body"] as? String else { return (nil, "bad claude") }
      let timeout = ((body["timeoutMs"] as? Double) ?? 120000) / 1000
      do { return (try await Claude.send(req, timeout: timeout), nil) }
      catch { return (nil, error.localizedDescription) }
    case "openai": // the OpenAI Responses API with the key from this iPhone's Keychain (Gubernos/Claude.swift)
      guard Claude.offered, let req = body["body"] as? String else { return (nil, "bad openai") }
      let timeout = ((body["timeoutMs"] as? Double) ?? 120000) / 1000
      do { return (try await Claude.sendOpenAI(req, timeout: timeout), nil) }
      catch { return (nil, error.localizedDescription) }
    case "gemini": // Google's Interactions API with the key from this iPhone's Keychain (Gubernos/Claude.swift)
      guard Claude.offered, let req = body["body"] as? String else { return (nil, "bad gemini") }
      let timeout = ((body["timeoutMs"] as? Double) ?? 120000) / 1000
      do { return (try await Claude.sendGemini(req, timeout: timeout), nil) }
      catch { return (nil, error.localizedDescription) }
    case "relay": // a bug report to the developer, sent from the phone alone, and its answers (Gubernos/Relay.swift)
      do {
        let r = try await Relay.send(body["method"] as? String ?? "GET", body["path"] as? String ?? "", body: body["body"] as? String ?? "")
        return (["status": r.status, "text": r.text], nil)
      } catch { return (nil, error.localizedDescription) }
    case "settings":
      shell.showSettings = true
      return (["ok": true], nil)
    default:
      return (nil, "unknown op \(op)")
    }
  }

  @MainActor
  private func nativeSettings() -> [String: Any] {
    var langs = Speech.languages.map { ["id": $0.id, "name": $0.name] }
    if !Speech.languages.contains(where: { $0.id == Speech.language }) { langs.append(["id": Speech.language, "name": Speech.language]) }
    return ["mac": shell.macAddress, "paired": !AppGroup.token.isEmpty, "folder": shell.vault.folder?.lastPathComponent ?? NSNull(),
            "reminders": Reminders.enabled, "checkins": Reminders.checkins, "agents": AgentWatch.enabled, "shareLog": AppLog.sharing == true,
            "language": Speech.language, "languages": langs, "version": Bundle.main.shortVersion, "ios": UIDevice.current.systemVersion]
            .merging(Claude.offered ? ["claudeKey": Claude.hasKey, "keyVendor": Claude.vendor ?? ""] : [:]) { a, _ in a }
  }

  // voice on the Mac's page: let the page use the mic (iOS still asks the owner once, with NSMicrophoneUsageDescription)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.grant) }

  // obsidian://, mailto:, Google Calendar and other sites open outside the app
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let url = action.request.url else { return decisionHandler(.allow) }
    let current = webView.url
    let inside = url.scheme == "app" || current == nil || url.host == current?.host || action.targetFrame?.isMainFrame == false
    if inside { return decisionHandler(.allow) }
    UIApplication.shared.open(url)
    decisionHandler(.cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task { @MainActor in Reminders.shared.pageReady(); AppLog.note("page loaded \(webView.url?.scheme == "app" ? "offline" : "online") \(Int(Date().timeIntervalSince(shell.modeAt) * 1000)) ms after the mode") }
    readPageColor(webView) { [shell] in withAnimation(.easeOut(duration: 0.25)) { shell.pageShown = true } }
    #if DEBUG
    selftest(webView)
    #endif
  }

  // a page that didn't load: no loader left over it (the page or the offline copy says what happened)
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { AppLog.note("page failed: \((error as NSError).code)"); Task { @MainActor in shell.pageShown = true } }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { AppLog.note("page didn't start: \((error as NSError).code)"); Task { @MainActor in shell.pageShown = true } }
  // iOS ended the page's process (memory, or long in the background): the view stays blank until loaded again
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { AppLog.note("page process ended by iOS: reloading"); webView.reload() }

  // the page's background, remembered for the next launch (Shell.pageColor)
  func readPageColor(_ webView: WKWebView, then done: (@MainActor () -> Void)? = nil) {
    webView.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") { [shell] value, _ in
      Task { @MainActor in
        if let css = value as? String { shell.remember(pageColor: css); webView.backgroundColor = shell.pageColor; webView.scrollView.backgroundColor = shell.pageColor; webView.underPageBackgroundColor = shell.pageColor }
        done?()
      }
    }
  }

  #if DEBUG
  // simulator tests: SIMCTL_CHILD_GUBERNOS_SELFTEST=1 → once the page is up, create one task through the app's own API
  private func selftest(_ webView: WKWebView) {
    // SIMCTL_CHILD_GUBERNOS_JS="…": run this script on the page once it's up (UI checks: open a card, screenshot with simctl)
    if let js = ProcessInfo.processInfo.environment["GUBERNOS_JS"], !js.isEmpty { webView.evaluateJavaScript("setTimeout(() => { \(js) }, 2500)") }
    // SIMCTL_CHILD_GUBERNOS_SWITCH_VAULT=/another/vault: once the page is up, "Choose another folder" with that one
    if let p = ProcessInfo.processInfo.environment["GUBERNOS_SWITCH_VAULT"], !p.isEmpty, shell.vault.folder?.path != p {
      Task { @MainActor in try? await Task.sleep(for: .seconds(4)); shell.vault.choose(URL(fileURLWithPath: p, isDirectory: true)) }
    }
    let mode = ProcessInfo.processInfo.environment["GUBERNOS_SELFTEST"] ?? ""
    guard webView.url?.scheme == "app", !mode.isEmpty else { return }
    if mode == "edit" { // an offline edit: complete the first open task with a date (queued for the Mac)
      webView.evaluateJavaScript("setTimeout(async () => { const s = await fetch('/api/state').then(r => r.json()); const t = s.tasks.find(x => x.status !== 'done' && x.due); const r = await fetch('/api/tasks/' + t.id + '/complete', { method: 'POST' }); await window.gubernosLocal.flush(); window.webkit.messageHandlers.gubernos.postMessage({ op: 'write', path: '/data/selftest.txt', text: 'edit ' + r.status + ' ' + t.id + ' ' + (await r.text()).slice(0, 200) }); }, 2500)")
      return
    }
    guard mode == "1" else { return }
    let js = "setTimeout(async () => { const r = await fetch('/api/tasks', { method: 'POST', body: JSON.stringify({ title: 'Selftest from the iOS app' }) }); await window.gubernosLocal.flush(); document.title = 'selftest ' + r.status; }, 1500)"
    webView.evaluateJavaScript(js)
  }
  #endif

  // target=_blank links
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url { UIApplication.shared.open(url) }
    return nil
  }
}

// app://local/<path> → web/<path> inside the app bundle.
final class BundleScheme: NSObject, WKURLSchemeHandler {
  private let root = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    guard let url = task.request.url else { return }
    var rel = url.path.removingPercentEncoding ?? url.path
    if rel.isEmpty || rel == "/" { rel = "/local.html" }
    let file = root.appendingPathComponent(String(rel.dropFirst())).standardizedFileURL
    guard file.path.hasPrefix(root.standardizedFileURL.path), let body = try? Data(contentsOf: file) else {
      task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
      task.didReceive(Data("not found".utf8))
      task.didFinish()
      return
    }
    let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let mime = file.pathExtension == "js" || file.pathExtension == "mjs" ? "text/javascript" : type
    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime, "Cache-Control": "no-cache"])!)
    task.didReceive(body)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

extension Bundle {
  var shortVersion: String { (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0" }
}
