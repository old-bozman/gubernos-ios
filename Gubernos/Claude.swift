import Foundation
import Security

// Claude through the Anthropic API from the phone itself, on the owner's own key, for when the Mac isn't there (gubernos
// local/llm.js: the chat, ✦ steps and inbox triage). The key is kept in this iPhone's Keychain (Connection → Claude API key)
// and only this file reads it: it goes to api.anthropic.com and nowhere else, and the page never sees it.
// For now only in the owner's own builds (Debug: scripts/build.sh device); TestFlight and the App Store (Release) don't offer it.
enum Claude {
  #if DEBUG
  static let offered = true
  #else
  static let offered = false
  #endif

  private static let service = "app.gubernos.claude-key"
  private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }

  static var hasKey: Bool { key != nil }
  private static var key: String? {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data, let k = String(data: data, encoding: .utf8), !k.isEmpty else { return nil }
    return k
  }
  // nil or "" removes it; this device only, readable once the phone has been unlocked after a restart (triage runs in the background)
  static func setKey(_ k: String?) {
    SecItemDelete(query as CFDictionary)
    guard let k = k?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty else { return }
    var add = query
    add[kSecValueData as String] = Data(k.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(add as CFDictionary, nil)
  }

  struct Failure: LocalizedError { let errorDescription: String? }

  // one Messages API request: the page's JSON in, the API's JSON out (as text both ways, so nothing is lost in between).
  // Busy (429, 5xx, 529 overloaded) is tried twice more, after 2 s and 6 s.
  static func send(_ body: String, timeout: TimeInterval) async throws -> String {
    guard let key else { throw Failure(errorDescription: "no Claude API key on this iPhone") }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = Data(body.utf8)
    var attempt = 0
    while true {
      let (data, response) = try await URLSession.shared.data(for: req)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      let text = String(data: data, encoding: .utf8) ?? ""
      if status == 200 { return text }
      if (status == 429 || status >= 500) && attempt < 2 {
        attempt += 1
        try await Task.sleep(nanoseconds: UInt64(attempt == 1 ? 2 : 6) * 1_000_000_000)
        continue
      }
      let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? text
      throw Failure(errorDescription: "Claude API \(status): \(message.prefix(300))")
    }
  }
}
