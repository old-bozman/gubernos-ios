import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Share → Gubernos: a page, a link or some text from any app goes to the inbox as an item, with an optional note on what
// it's for. To the Mac's POST /api/items {url, title, text, note} (its address from the app, Shared/AppGroup.swift); the
// Mac reads the page and its triage agent says what it is (gubernos lib/triage.js). Without the Mac it waits in the App
// Group's queue, which the app moves to its outbox (Gubernos/Outbox.swift) and sends when the Mac is back.
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let model = Shared()
    let host = UIHostingController(rootView: ShareView(model: model, close: { [weak self] in
      self?.extensionContext?.completeRequest(returningItems: nil)
    }))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
    Task { await model.load(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
  }
}

@MainActor
final class Shared: ObservableObject {
  @Published var url: URL?
  @Published var title = ""
  @Published var text = ""
  @Published var note = ""
  @Published var state: String?   // nil | sending | sent | queued

  func load(_ items: [NSExtensionItem]) async {
    for item in items {
      if title.isEmpty, let t = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { title = t }
      for p in item.attachments ?? [] {
        if url == nil, p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, u.scheme?.hasPrefix("http") == true { url = u; continue }
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let s = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
          let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
          // a link shared as text (Telegram, X): the link; else the text
          if url == nil, let u = URL(string: t), u.scheme?.hasPrefix("http") == true, !t.contains(" ") { url = u } else if text.isEmpty { text = t }
        }
      }
    }
    if title == url?.absoluteString || title == text { title = "" } // the page's title comes from the Mac then
  }

  var body: [String: Any] {
    var b: [String: Any] = [:]
    if let url { b["url"] = url.absoluteString; b["source"] = "clipping" } else { b["source"] = "manual" }
    if !title.isEmpty { b["title"] = title }
    if !text.isEmpty { b["text"] = text }
    if !note.trimmingCharacters(in: .whitespaces).isEmpty {
      if url != nil { b["note"] = note } else { b["text"] = [note, text].filter { !$0.isEmpty }.joined(separator: "\n\n") }
    }
    return b
  }

  func send() async {
    state = "sending"
    let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
    var addr = AppGroup.macAddress.trimmingCharacters(in: .whitespaces)
    if !addr.isEmpty, !addr.contains("://") { addr = "https://\(addr)" }
    if let base = URL(string: addr), !addr.isEmpty, let u = URL(string: "/api/items", relativeTo: base) {
      var req = URLRequest(url: u, timeoutInterval: 8)
      req.addMacToken()
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = json
      if let (_, r) = try? await URLSession.shared.data(for: req), let code = (r as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) { state = "sent"; return }
    }
    AppGroup.queue(["method": "POST", "url": "/api/items", "body": String(data: json, encoding: .utf8) ?? "{}",
                    "at": ISO8601DateFormatter().string(from: Date()), "why": "shared without the Mac (Share sheet)"])
    state = "queued"
  }
}

struct ShareView: View {
  @ObservedObject var model: Shared
  let close: () -> Void
  @FocusState private var noteFocused: Bool

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(model.url == nil ? "Title" : "Title (the page's, if empty)", text: $model.title, axis: .vertical).lineLimit(1...3)
          if let u = model.url { Text(u.absoluteString).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
          if !model.text.isEmpty { Text(model.text).font(.footnote).foregroundStyle(.secondary).lineLimit(4) }
        }
        Section {
          TextField("What for? Read, try, buy… (optional)", text: $model.note, axis: .vertical).lineLimit(2...5).focused($noteFocused)
        } footer: {
          Text(footer)
        }
      }
      .navigationTitle("To the inbox")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
        ToolbarItem(placement: .confirmationAction) {
          Button(model.state == "sending" ? "Saving…" : "Save") { Task { await model.send(); try? await Task.sleep(for: .milliseconds(model.state == "sent" ? 600 : 1400)); close() } }
            .disabled(model.state != nil || (model.url == nil && model.text.isEmpty && model.note.isEmpty))
        }
      }
    }
  }

  private var footer: String {
    switch model.state {
    case "sent": return "✓ In the inbox — the agent will say what it is."
    case "queued": return "✓ Saved on the iPhone — it goes to the inbox when your Mac is reachable."
    default: return model.url != nil ? "The Mac keeps the page's text with it." : ""
    }
  }
}
