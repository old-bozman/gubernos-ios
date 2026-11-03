import UIKit
import UserNotifications

// APNs: the Mac pushes straight to this app (gubernos lib/apns.js). "Agent finished / blocked" arrives the moment it
// happens, and so does Google expiring. Reminders and check-ins only come by push when this app doesn't ring them
// itself (Settings → reminders / check-ins, Reminders.swift): the Mac is told which with the token, so nothing rings twice.
// The token goes to the Mac (POST /api/push/apns) when iOS hands it over and each time the app finds the Mac, with
// "alerts": whether iOS shows this app's notifications — off in Settings → the Mac sends it nothing (on another install
// the text would pass through the relay for nothing).
// env: sandbox for a build from Xcode / build.sh (aps-environment development), production for TestFlight / App Store.
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    application.registerForRemoteNotifications()
    Actions.register()          // notification buttons (Gubernos/Reminders.swift), also shown on the watch
    WatchLink.shared.activate() // the watch app talks to the Mac through here; also when iOS wakes the app for it
    return true
  }
  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    Task { @MainActor in
      Push.token = token
      await Push.sendToken()
    }
  }
  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    print("[push] no APNs token: \(error.localizedDescription)")
  }
}

@MainActor
enum Push {
  static var token: String? {
    get { UserDefaults.standard.string(forKey: "apnsToken") }
    set { UserDefaults.standard.set(newValue, forKey: "apnsToken") }
  }
  // the Mac has this phone's token and can push (its APNs key is set up): AgentWatch then leaves "agent finished" to it
  static var live: Bool {
    get { UserDefaults.standard.bool(forKey: "apnsLive") }
    set { UserDefaults.standard.set(newValue, forKey: "apnsLive") }
  }

  // development (sandbox) or production, from the signing profile inside the app; none (App Store) → production
  static let env: String = {
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
          let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
          let r = text.range(of: #"<key>aps-environment</key>\s*<string>(\w+)</string>"#, options: .regularExpression) else { return "production" }
    return text[r].contains("development") ? "sandbox" : "production"
  }()

  static func sendToken(base given: URL? = nil) async {
    guard let token, let base = given ?? macURL() else { return }
    var req = URLRequest(url: base.appendingPathComponent("api/push/apns"), timeoutInterval: 8)
    req.addMacToken()
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    let alerts = status == .authorized || status == .provisional || status == .ephemeral
    let body: [String: Any] = ["token": token, "env": env, "name": UIDevice.current.name, "alerts": alerts,
                               "local": ["reminders": Reminders.enabled, "checkins": Reminders.checkins]]
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    live = json["configured"] as? Bool ?? false
  }

  private static func macURL() -> URL? {
    var text = (UserDefaults.standard.string(forKey: "macAddress") ?? "").trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "https://\(text)" }
    return URL(string: text)
  }
}
