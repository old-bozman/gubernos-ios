import Foundation
import JavaScriptCore

// "Add to Gubernos" from outside the app (Siri, Shortcuts, the Action button): the text is read by the web app's own quick-add
// parser (web/parse.js + recur.js, run in JavaScriptCore — dates, times, #project, p1, @agent, repeats) and written as a
// new task file in the vault, in the format gubernos's createTask writes (lib/vault.js). A new file never conflicts.
enum QuickCapture {
  struct Added { let id: String; let title: String; let due: String?; let reminder: String?; let project: String? }

  static func add(_ raw: String, vault: URL, data: URL) throws -> Added {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw ShellError("Nothing to add") }
    let p = parse(text, projects: projects(in: vault)) ?? ["title": text]
    let title = (p["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? text
    let now = Date()
    let stamp = DateFormatter(); stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.dateFormat = "yyyyMMdd-HHmmss"
    var id = "\(stamp.string(from: now))-\(slugify(title))"
    var n = 2
    while FileManager.default.fileExists(atPath: vault.appendingPathComponent("10_tasks/\(id).md").path) { id = "\(stamp.string(from: now))-\(slugify(title))-\(n)"; n += 1 }
    let assigned = (p["assigned"] as? String) ?? "me"
    let str = { (k: String) -> String? in (p[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    let q = { (s: String) -> String in // a JSON string is a valid YAML double-quoted scalar
      (try? String(data: JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\(s)\"" }
    let labels = (p["labels"] as? [String] ?? []).map(q).joined(separator: ", ")
    var lines = [
      "type: task", "aliases: [\(q(title))]", "title: \(q(title))", "status: \(assigned == "someone" ? "wait" : "new")",
      "priority: \(str("priority") ?? "planned")", "assigned: \(assigned)",
      "project: \(str("project").map { "\"[[\($0)]]\"" } ?? "null")",
      "due: \(str("due") ?? "null")", "deadline: \(str("deadline") ?? "null")", "reminder: \(str("reminder") ?? "null")",
      "recurrence: \(str("recurrence").map(q) ?? "null")", "labels: [\(labels)]", "source: manual",
    ]
    if assigned == "agent" { lines.append("agent_state: queued"); if let a = str("agent") { lines.append("agent: \(a)") } }
    let body = "---\n\(lines.joined(separator: "\n"))\n---\n\n# \(title)\n\n## Subtasks\n\n- [ ]\n"
    try VaultStore.write(path: "/vault/10_tasks/\(id).md", text: body, vault: vault, data: data)
    return Added(id: id, title: title, due: str("due"), reminder: str("reminder"), project: str("project"))
  }

  // The active projects ({slug, title}) for #project matching.
  static func projects(in vault: URL) -> [[String: String]] {
    let dir = vault.appendingPathComponent("20_projects")
    return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).compactMap { url in
      guard url.pathExtension == "md", let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
      if text.range(of: #"(?m)^status:\s*done"#, options: .regularExpression) != nil { return nil }
      let h1 = text.range(of: #"(?m)^# .+$"#, options: .regularExpression).map { String(text[$0].dropFirst(2)) }
      let slug = url.deletingPathExtension().lastPathComponent
      return ["slug": slug, "title": h1 ?? slug]
    }
  }

  // web/parse.js's parseQuick in JavaScriptCore. The ES modules become two closures (they share helper names).
  static func parse(_ text: String, projects: [[String: String]]) -> [String: Any]? {
    guard let web = Bundle.main.resourceURL?.appendingPathComponent("web"),
          let recur = try? String(contentsOf: web.appendingPathComponent("recur.js"), encoding: .utf8),
          let parse = try? String(contentsOf: web.appendingPathComponent("parse.js"), encoding: .utf8),
          let ctx = JSContext() else { return nil }
    let classic = { (s: String) in
      s.components(separatedBy: "\n").filter { !$0.hasPrefix("import ") }.joined(separator: "\n")
        .replacingOccurrences(of: "export function", with: "function").replacingOccurrences(of: "export const", with: "const")
    }
    ctx.evaluateScript("""
      var __recur = (function () { \(classic(recur))
        return { parseRepeat }; })();
      var __parse = (function () { const { parseRepeat } = __recur; \(classic(parse))
        return { parseQuick }; })();
      """)
    let today = DateFormatter(); today.locale = Locale(identifier: "en_US_POSIX"); today.dateFormat = "yyyy-MM-dd"
    ctx.setObject(text, forKeyedSubscript: "__text" as NSString)
    ctx.setObject(projects, forKeyedSubscript: "__projects" as NSString)
    ctx.setObject(today.string(from: Date()), forKeyedSubscript: "__today" as NSString)
    let json = ctx.evaluateScript("JSON.stringify(__parse.parseQuick(__text, { projects: __projects, today: __today }))")?.toString()
    guard let json, let data = json.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  // The file-name slug, as lib/vault.js makes it (Russian transliterated, accents dropped).
  static func slugify(_ s: String) -> String {
    let tr: [Character: String] = ["а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i", "й": "y",
      "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts",
      "ч": "ch", "ш": "sh", "щ": "sch", "ы": "y", "э": "e", "ю": "yu", "я": "ya"]
    let low = s.lowercased()
    let mapped = low.map { tr[$0] ?? String($0) }.joined().folding(options: .diacriticInsensitive, locale: nil)
    var out = mapped.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    if out.count > 60 { out = String(out.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
    return out.isEmpty ? "task" : out
  }
}
