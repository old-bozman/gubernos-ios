import Foundation
import Security

// The model from the phone itself, on the owner's own key, for when the Mac isn't there (gubernos local/llm.js: the chat,
// ✦ steps, inbox triage, voice): Claude through the Anthropic API, OpenAI through its Responses API (2026-11-18), or Google's
// Gemini through its Interactions API (2026-11-19, the free one) — which one by the key (sk-ant-, AIza or AQ., else OpenAI's sk-). One key at a time, kept in this iPhone's Keychain (Connection → API key);
// only this file reads it: it goes to that company's API and nowhere else, and the page never sees it.
// Offered to everyone since 2026-11-18 (it was the owner's Debug builds only). Before a key is kept the owner agrees, in
// so many words, that the app sends their data to Anthropic (App Review Guideline 5.1.2(i): third-party AI), and the key is
// checked with Anthropic.
enum Claude {
  static let offered = true

  static func vendorOf(_ k: String) -> String { k.hasPrefix("sk-ant-") ? "anthropic" : k.hasPrefix("AIza") || k.hasPrefix("AQ.") ? "gemini" : "openai" }
  static var vendor: String? { key.map(vendorOf) }
  static func company(_ v: String) -> String { v == "anthropic" ? "Anthropic" : v == "gemini" ? "Google" : "OpenAI" }

  // nil = the company accepts the key; otherwise why not (listing the models costs nothing)
  static func check(_ k: String) async -> String? {
    let k = k.components(separatedBy: .whitespacesAndNewlines).joined() // copied across a line break: a space and a newline inside
    guard k.range(of: "^[A-Za-z0-9_.-]{20,400}$", options: .regularExpression) != nil else { return "That doesn't look like an API key (Anthropic's start with sk-ant-, OpenAI's with sk-, Google's with AQ. or AIza)." }
    let v = vendorOf(k), name = company(v)
    let models = ["anthropic": "https://api.anthropic.com/v1/models", "gemini": "https://generativelanguage.googleapis.com/v1/models"][v] ?? "https://api.openai.com/v1/models"
    var req = URLRequest(url: URL(string: models)!, timeoutInterval: 15)
    if v == "anthropic" { req.setValue(k, forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
    else if v == "gemini" { req.setValue(k, forHTTPHeaderField: "x-goog-api-key") }
    else { req.setValue("Bearer \(k)", forHTTPHeaderField: "authorization") }
    do {
      let (_, response) = try await URLSession.shared.data(for: req)
      switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
      case 200: return nil
      case 400, 401, 403: return "\(name) didn't accept this key. Nothing was saved."
      case let s: return "\(name) answered \(s) while checking the key. Nothing was saved."
      }
    } catch { return "Couldn't reach \(name) to check the key: \(error.localizedDescription)" }
  }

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
    guard let k = k?.components(separatedBy: .whitespacesAndNewlines).joined(), !k.isEmpty else { return }
    var add = query
    add[kSecValueData as String] = Data(k.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(add as CFDictionary, nil)
  }

  struct Failure: LocalizedError { let errorDescription: String? }

  // one Messages API request: the page's JSON in, the API's JSON out (as text both ways, so nothing is lost in between).
  // Busy (429, 5xx, 529 overloaded) is tried twice more, after 2 s and 6 s.
  static func send(_ body: String, timeout: TimeInterval) async throws -> String {
    guard let key, vendorOf(key) == "anthropic" else { throw Failure(errorDescription: "no Claude API key on this iPhone") }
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

  // one Responses API request (gubernos lib/openai-loop.js shapes it): JSON text in and out, busy tried twice more
  static func sendOpenAI(_ body: String, timeout: TimeInterval) async throws -> String {
    guard let key, vendorOf(key) == "openai" else { throw Failure(errorDescription: "no Claude API key on this iPhone") } // the page's NO_KEY
    var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = Data(body.utf8)
    var attempt = 0
    while true {
      let (data, response) = try await URLSession.shared.data(for: req)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      let text = String(data: data, encoding: .utf8) ?? ""
      if status == 200 { return text }
      let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
      if ((status == 429 && error?["code"] as? String != "insufficient_quota") || status >= 500) && attempt < 2 {
        attempt += 1
        try await Task.sleep(nanoseconds: UInt64(attempt == 1 ? 2 : 6) * 1_000_000_000)
        continue
      }
      if error?["code"] as? String == "insufficient_quota" { throw Failure(errorDescription: "the OpenAI account is out of credit (platform.openai.com → Billing)") }
      throw Failure(errorDescription: "OpenAI API \(status): \((error?["message"] as? String ?? text).prefix(300))")
    }
  }

  // one Interactions API request (gubernos lib/gemini-loop.js shapes it): JSON text in and out, busy tried twice more; a free
  // key past its daily quota (429 that says per day) isn't retried
  static func sendGemini(_ body: String, timeout: TimeInterval) async throws -> String {
    guard let key, vendorOf(key) == "gemini" else { throw Failure(errorDescription: "no Claude API key on this iPhone") } // the page's NO_KEY
    var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1/interactions")!, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = Data(body.utf8)
    var attempt = 0
    while true {
      let (data, response) = try await URLSession.shared.data(for: req)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      let text = String(data: data, encoding: .utf8) ?? ""
      if status == 200 { return text }
      let message = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? text
      let daily = message.range(of: "per.?day|daily", options: [.regularExpression, .caseInsensitive]) != nil
      if ((status == 429 && !daily) || status >= 500) && attempt < 2 {
        attempt += 1
        try await Task.sleep(nanoseconds: UInt64(attempt == 1 ? 2 : 6) * 1_000_000_000)
        continue
      }
      if status == 429 { throw Failure(errorDescription: "the free Gemini quota is used up for now: try again later (aistudio.google.com shows the limits)") }
      throw Failure(errorDescription: "Gemini API \(status): \(message.prefix(300))")
    }
  }
}
