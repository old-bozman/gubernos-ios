import SwiftUI

// First launch without the Mac in reach: pick the vault folder (and optionally the Mac's address).
struct SetupView: View {
  @EnvironmentObject var shell: Shell
  @State private var picking: Pick?
  @State private var owner = ""
  enum Pick: Identifiable { case existing, new; var id: Self { self } }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        Image(systemName: "checkmark.circle").font(.system(size: 56)).foregroundStyle(.red).padding(.top, 40)
        Text(Brand.name).font(.largeTitle.bold())
        Text("Your personal OS: today, habits, goals and AI agents that do the busywork. It runs on your Mac; this iPhone connects to it.")
          .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
        // the main path: the Mac side isn't in the App Store — the site's one-sentence install, done on the Mac, then pairing
        VStack(spacing: 10) {
          ShareLink(item: Brand.install) { Label("Set up on your Mac", systemImage: "laptopcomputer") }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
          Text("Sends the link to your Mac (AirDrop, Messages, Mail). There you paste one sentence into your AI agent and it sets everything up.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Link("Open the page here", destination: Brand.install).font(.subheadline)
        }.padding(.horizontal)
        VStack(spacing: 6) {
          Text("Already set up?").font(.subheadline.bold())
          Text("On the Mac open Settings → Your Mac → iPhone and other devices → Connect your iPhone and point this iPhone's Camera at the code.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("Mac address…") { shell.showSettings = true }.font(.subheadline)
        }.padding(.horizontal).padding(.top, 8)
        Divider().padding(.horizontal, 40).padding(.vertical, 6)
        // without the Mac: a folder in iCloud, read and add only (no agents, chat, calendar)
        VStack(spacing: 10) {
          Text("Or use the phone on its own").font(.subheadline.bold())
          Text("Limited: your system as plain files in an iCloud folder; you can read it and add tasks and notes. No agents, chat or calendar.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          TextField("Your name (optional)", text: $owner).textFieldStyle(.roundedBorder).textContentType(.givenName).frame(maxWidth: 320)
          Button("Start a new system") { picking = .new }.buttonStyle(.bordered)
          Text("Pick an empty folder — or make one in the picker: iCloud Drive → New Folder.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("Use my existing folder") { picking = .existing }
          Text("The one with CLAUDE.md, 10_tasks and 20_projects (made on your Mac, in Obsidian's folder or iCloud Drive).").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.horizontal)
        if let e = shell.vault.lastError { Text(e).foregroundStyle(.red).font(.footnote).multilineTextAlignment(.center).padding(.horizontal) }
      }
      .padding()
    }
    .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), allowedContentTypes: [.folder]) { result in
      guard case .success(let url) = result else { return }
      if picking == .new { shell.vault.createSystem(in: url, owner: owner) } else { shell.vault.choose(url) }
      picking = nil
    }
  }
}

// The connection: the Mac's address and the files used when the Mac is away. The app's other settings (notifications,
// voice without the Mac) are on the page's Settings → This iPhone (WebView.swift ops native / setNative).
struct SettingsView: View {
  @EnvironmentObject var shell: Shell
  @Environment(\.dismiss) private var dismiss
  @State private var picking = false
  @State private var claudeKey = ""
  @State private var hasKey = Claude.hasKey
  @State private var askConsent = false
  @State private var checkingKey = false
  @State private var keyError: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("https://your-mac.tailnet.ts.net", text: $shell.macAddress)
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
          if AppGroup.token.isEmpty { Link("Set up \(Brand.name) on your Mac…", destination: Brand.install) }
        } header: { Text("Mac") } footer: {
          Text("The address of \(Brand.name) on your Mac (Tailscale). When it answers, you get the full app — agents, chat, voice, Google. Otherwise the phone works from the folder below." + (AppGroup.token.isEmpty ? " Easiest: on the Mac open Settings → Your Mac → iPhone and other devices → Connect your iPhone and point this iPhone's Camera at the code — it fills this in." : " Paired with the Mac ✓"))
        }
        Section {
          Text(shell.vault.folder?.lastPathComponent ?? (shell.vault.isMirror ? "A copy from your Mac" : "Not chosen")).foregroundStyle(.secondary)
          Button(shell.vault.folder == nil ? "Use a folder in iCloud instead" : "Choose another folder") { picking = true }
        } header: { Text("Your files when the Mac is away") } footer: {
          Text(shell.vault.folder == nil
            ? "The phone keeps a copy of your files from the Mac and works from it when the Mac can't be reached; changes made then go to the Mac when it's back. Only if your files are in iCloud: pick that folder."
            : "Without the Mac the phone reads everything here and can save new tasks and notes; other changes need the Mac.")
        }
        if Claude.offered { Section {
          if hasKey {
            Text("Set ✓").foregroundStyle(.secondary)
            Button("Remove the key", role: .destructive) { Claude.setKey(nil); hasKey = false }
          } else {
            SecureField("sk-ant-… or sk-…", text: $claudeKey).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(checkingKey ? "Checking…" : "Save") { keyError = nil; askConsent = true }
              .disabled(checkingKey || claudeKey.trimmingCharacters(in: .whitespaces).isEmpty)
            if let keyError { Text(keyError).foregroundStyle(.red) }
          }
        } header: { Text("AI API key") } footer: {
          Text("With your own API key from Anthropic (console.anthropic.com → API keys) or OpenAI (platform.openai.com → API keys) the chat, ✦ steps, inbox triage and voice work on the phone when the Mac is away; each request is paid on that account. The key stays in this iPhone's Keychain and goes only to that company.")
        } }
        Section { Text("Version \(Bundle.main.shortVersion)").foregroundStyle(.secondary) }
      }
      // App Review 5.1.2(i): what goes to a third-party AI, and the owner's explicit yes, before anything is sent
      .alert("Send your data to \(Claude.company(Claude.vendorOf(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines))))?", isPresented: $askConsent) {
        Button("Allow and save") {
          checkingKey = true
          Task {
            let problem = await Claude.check(claudeKey)
            checkingKey = false
            if let problem { keyError = problem; return }
            Claude.setKey(claudeKey); claudeKey = ""; hasKey = Claude.hasKey
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("When your Mac can't be reached, Gubernos sends what the chat, ✦ steps, inbox triage and voice need (your message or words, the task or note, and related tasks) to \(Claude.company(Claude.vendorOf(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines)))) under your key and its terms. Nothing goes to us. You can remove the key at any time.")
      }
      .navigationTitle("Connection")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss(); shell.resolveMode() } } }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
        if case .success(let url) = result { shell.vault.choose(url) }
      }
    }
  }
}
