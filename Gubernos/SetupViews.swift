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
        Text("Your system lives in a folder in iCloud: plain Markdown files you own (they open in Obsidian too). The phone works from that folder; with \(Brand.name) on your Mac you also get agents, chat, voice and calendar.")
          .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
        // the Mac side isn't in the App Store: the site's one-sentence install (send the link over, it's done on the Mac)
        VStack(spacing: 8) {
          Text("Not on your Mac yet? Paste one sentence into your AI agent there and it sets everything up.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          HStack(spacing: 12) {
            ShareLink("Send the link to my Mac", item: Brand.install)
            Link("Open", destination: Brand.install)
          }.font(.subheadline)
        }.padding(.horizontal)
        Divider().padding(.horizontal, 40)
        VStack(spacing: 10) {
          TextField("Your name (optional)", text: $owner).textFieldStyle(.roundedBorder).textContentType(.givenName).frame(maxWidth: 320)
          Button("Start a new system") { picking = .new }.buttonStyle(.borderedProminent).tint(.red)
          Text("Pick an empty folder — or make one in the picker: iCloud Drive → New Folder.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.top, 6)
        Divider().padding(.horizontal, 40)
        Button("Use my existing folder") { picking = .existing }
        Text("The one with CLAUDE.md, 10_tasks and 20_projects (made on your Mac, in Obsidian's folder or iCloud Drive).").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
        Button("Mac address…") { shell.showSettings = true }.padding(.top, 4)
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

// Settings of the shell itself (the web app has its own Settings screen).
struct SettingsView: View {
  @EnvironmentObject var shell: Shell
  @Environment(\.dismiss) private var dismiss
  @State private var picking = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("https://your-mac.tailnet.ts.net", text: $shell.macAddress)
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
          if AppGroup.token.isEmpty { Link("Set up \(Brand.name) on your Mac…", destination: Brand.install) }
        } header: { Text("Mac") } footer: {
          Text("The address of \(Brand.name) on your Mac (Tailscale). When it answers, you get the full app — agents, chat, voice, Google. Otherwise the phone works from the folder below." + (AppGroup.token.isEmpty ? " Easiest: on the Mac open Settings → Connections → Pair a device and point this iPhone's Camera at the code — it fills this in." : " Paired with the Mac ✓"))
        }
        Section {
          Text(shell.vault.folder?.lastPathComponent ?? "Not chosen").foregroundStyle(.secondary)
          Button("Choose another folder") { picking = true }
        } header: { Text("System folder in iCloud") } footer: {
          Text("Without the Mac the phone reads everything here and can save new tasks and notes; other changes need the Mac.")
        }
        Section {
          Toggle("Reminders on this iPhone", isOn: Binding(get: { Reminders.enabled }, set: { Reminders.enabled = $0 }))
          Toggle("Morning plan & evening check-in", isOn: Binding(get: { Reminders.checkins }, set: { Reminders.checkins = $0 }))
          Toggle("Agent finished or blocked", isOn: Binding(get: { AgentWatch.enabled }, set: { AgentWatch.enabled = $0 }))
        } footer: {
          Text("They ring from the phone itself, even without the Mac or network; the icon shows the Today count. \"Agent finished\" comes when iOS lets the app look at the Mac in the background — minutes to hours later, not instantly. If the home-screen web app also notifies you, turn off \"Reminder pushes\" and \"Morning & evening pushes from the Mac\" in the web app's Settings to avoid doubles.")
        }
        Section {
          Picker("Language", selection: Binding(get: { Speech.language }, set: { Speech.language = $0 })) {
            ForEach(Speech.languages, id: \.id) { Text($0.name).tag($0.id) }
            if !Speech.languages.contains(where: { $0.id == Speech.language }) { Text(Speech.language).tag(Speech.language) }
          }
        } header: { Text("Voice without the Mac") } footer: {
          Text("Without the Mac the mic uses the iPhone's own speech recognition, on the phone. It needs one language; with the Mac, voice understands any.")
        }
        Section { Text("Version \(Bundle.main.shortVersion)").foregroundStyle(.secondary) }
      }
      .navigationTitle("iPhone app")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss(); shell.resolveMode() } } }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
        if case .success(let url) = result { shell.vault.choose(url) }
      }
    }
  }
}
