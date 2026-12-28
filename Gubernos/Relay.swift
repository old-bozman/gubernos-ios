import Foundation

// Bug reports and ideas the owner sends from this iPhone with no Mac (menu → Report bug / idea; gubernos lib/feedback.js runs
// in the page): the page asks, this sends. Only to the developer's relay, and only its report paths: a new report, the
// answers to one, a reply (gubernos relay/worker.js). With a Mac, the Mac sends them.
enum Relay {
  private static var base: String {
    #if DEBUG
    if let test = ProcessInfo.processInfo.environment["GUBERNOS_RELAY"], !test.isEmpty { return test } // the simulator check's own
    #endif
    return "https://relay.gubernos.app"
  }

  static func allowed(_ method: String, _ path: String) -> Bool {
    let key = "\\?key=[A-Za-z0-9_-]{1,64}$"
    switch method {
    case "POST": return path == "/feedback" || path.range(of: "^/feedback/[0-9]{1,9}/reply" + key, options: .regularExpression) != nil
    case "GET": return path.range(of: "^/feedback/[0-9]{1,9}" + key, options: .regularExpression) != nil
    default: return false
    }
  }

  static func send(_ method: String, _ path: String, body: String) async throws -> (status: Int, text: String) {
    guard allowed(method, path), let url = URL(string: base + path) else { throw ShellError("not a report") }
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.httpMethod = method
    if method == "POST" { req.setValue("application/json", forHTTPHeaderField: "content-type"); req.httpBody = Data(body.utf8) }
    let (data, response) = try await URLSession.shared.data(for: req)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
  }
}
