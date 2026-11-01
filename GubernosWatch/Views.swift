import SwiftUI
import WatchKit

enum Route: Hashable { case pick(String), timer(String), proto }

struct HomeView: View {
  @EnvironmentObject var store: Store
  var body: some View {
    Screens().id(store.epoch) // a new epoch = fresh screens, as after a restart
      .fullScreenCover(isPresented: $store.recordNow) { RecordView() }
  }
}

struct Screens: View {
  @EnvironmentObject var store: Store
  @AppStorage("recordOnOpen") private var recordOnOpen = true
  @State private var path: [Route] = []

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Button { store.recordNow = true } label: {
          Label("Note", systemImage: "mic.fill").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .listItemTint(.red)

        NavigationLink(value: Route.proto) {
          VStack(alignment: .leading, spacing: 2) {
            Label("Protocol", systemImage: "checklist").font(.headline)
            if let g = store.current { Text("\(g.title) · \(g.done) of \(g.habits.count)").font(.footnote).foregroundStyle(.secondary) }
          }
        }

        if !store.notes.isEmpty {
          Section("Recent notes") { ForEach(store.notes.prefix(4)) { NoteRow(note: $0) } }
        }

        Section("Timers") {
          ForEach(store.running) { c in
            NavigationLink(value: Route.timer(c.id)) {
              VStack(alignment: .leading, spacing: 2) {
                Text(c.title).lineLimit(2)
                Text(timerInterval: Date()...c.end, countsDown: true).font(.title3.monospacedDigit()).foregroundStyle(.orange)
              }
            }
          }
          ForEach(store.habits.filter { h in !store.running.contains { $0.slug == h.slug } }) { h in
            NavigationLink(value: Route.pick(h.slug)) {
              HStack {
                Image(systemName: h.isDone ? "checkmark.circle.fill" : "timer").foregroundStyle(h.isDone ? .green : .secondary)
                VStack(alignment: .leading) {
                  Text(h.title).lineLimit(2)
                  Text(h.entry?.note.map { "\($0) today" } ?? "\(h.timer ?? 15) min").font(.footnote).foregroundStyle(.secondary)
                }
              }
            }
          }
          if store.habits.isEmpty {
            Text(store.loading ? "Loading…" : store.dayError ?? "No habits with minutes today").font(.footnote).foregroundStyle(.secondary)
          }
        }

        Section {
          Toggle("Record when opened", isOn: $recordOnOpen)
        } footer: {
          Text("Opening the app starts a note. The complication and the Action button always do.")
        }
      }
      .navigationTitle(Brand.name)
      .navigationDestination(for: Route.self) { r in
        switch r {
        case .pick(let slug): if let h = store.all.first(where: { $0.slug == slug }) { PickView(habit: h, path: $path) }
        case .timer(let id): TimerView(id: id)
        case .proto: ProtocolView(path: $path)
        }
      }
      .onChange(of: store.showTimer) { _, id in if let id { path = [.timer(id)]; store.showTimer = nil } }
      .onChange(of: store.showProtocol) { _, on in if on { path = [.proto]; store.showProtocol = false } }
      .onAppear { if store.showProtocol { path = [.proto]; store.showProtocol = false } }
      .refreshable { await store.loadDay() }
      .task { await store.loadDay() }
    }
  }
}

struct NoteRow: View {
  let note: Store.Note
  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: icon).foregroundStyle(color).font(.footnote).padding(.top, 2)
      VStack(alignment: .leading, spacing: 1) {
        Text(note.text.isEmpty ? status : note.text).font(.footnote).lineLimit(3).foregroundStyle(note.text.isEmpty ? .secondary : .primary)
        if !note.text.isEmpty, note.state == "queued" { Text("waits for the Mac").font(.caption2).foregroundStyle(.secondary) }
      }
    }
  }
  private var stale: Bool { Date().timeIntervalSince(note.at) > 120 }
  private var status: String {
    switch note.state {
    case "sending": return stale ? "Waiting for the iPhone…" : "Sending…"
    case "delivered": return "On the iPhone — transcribing…"
    case "empty": return "Nothing heard"
    default: return "Saved"
    }
  }
  private var icon: String {
    switch note.state {
    case "saved": return "checkmark.circle.fill"
    case "queued": return "clock"
    case "empty": return "speaker.slash"
    default: return "arrow.up.circle"
    }
  }
  private var color: Color { note.state == "saved" ? .green : note.state == "empty" ? .orange : .secondary }
}

// Recording: starts at once; the big button sends, ✕ throws it away.
struct RecordView: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @StateObject private var rec = Recorder()
  @State private var error: String?
  @State private var sent = false

  var body: some View {
    VStack(spacing: 8) {
      if let error {
        Text(error).font(.footnote).multilineTextAlignment(.center)
        Button("Close") { dismiss() }
      } else if sent {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(.green)
        Text("To the inbox").font(.footnote)
      } else {
        if let s = rec.started {
          Text(timerInterval: s...s.addingTimeInterval(Recorder.maxSeconds), countsDown: false).font(.title2.monospacedDigit())
        } else {
          Text("0:00").font(.title2.monospacedDigit()).foregroundStyle(.secondary)
        }
        Bars(level: rec.level).frame(height: 26)
        Button(action: send) {
          Image(systemName: "arrow.up").font(.system(size: 30, weight: .bold))
            .frame(width: 84, height: 84).background(Circle().fill(.red)).foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .disabled(rec.started == nil)
        .accessibilityLabel("Send the note")
      }
    }
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button { rec.cancel(); dismiss() } label: { Image(systemName: "xmark") } }
    }
    .task {
      do { try await rec.start(); WKInterfaceDevice.current().play(.start) } catch { self.error = error.localizedDescription }
    }
    .onDisappear { if rec.started != nil { rec.cancel() } }
  }

  private func send() {
    guard let r = rec.stop() else { dismiss(); return }
    let id = r.url.deletingPathExtension().lastPathComponent
    let at = Date().addingTimeInterval(-r.seconds)
    store.noteSent(id: id, at: at)
    Link.shared.sendNote(r.url, id: id, at: at)
    WKInterfaceDevice.current().play(.success)
    sent = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { dismiss() }
  }
}

struct Bars: View {
  let level: Float
  @State private var history: [Float] = Array(repeating: 0, count: 16)
  var body: some View {
    HStack(spacing: 3) {
      ForEach(history.indices, id: \.self) { i in
        Capsule().fill(.red.opacity(0.85)).frame(width: 4, height: max(3, CGFloat(history[i]) * 26))
      }
    }
    .onChange(of: level) { _, v in history = Array(history.dropFirst()) + [v] }
  }
}

// Today's protocol: the block that is now first (AM / Day / PM), each habit with its check-in. Tap = done (again = undo;
// a quit habit: kept); a habit with a timer opens the timer (swipe right → Done, or Undo once checked). Swipe: Minimum, Skip, Slipped. Habits filled
// in automatically (Health, Oura) or checked on Daily reflection are shown, not tapped.
struct ProtocolView: View {
  @EnvironmentObject var store: Store
  @Binding var path: [Route]
  var body: some View {
    List {
      ForEach(store.groups) { g in
        Section {
          ForEach(g.habits) { HabitRow(habit: $0, path: $path) }
        } header: {
          HStack { Text(g.title); Spacer(); Text("\(g.done)/\(g.habits.count)").monospacedDigit() }
        }
      }
      if store.all.isEmpty {
        Text(store.loading ? "Loading…" : store.dayError ?? "No habits today").font(.footnote).foregroundStyle(.secondary)
      }
    }
    .navigationTitle("Protocol")
    .refreshable { await store.loadDay() }
  }
}

struct HabitRow: View {
  @EnvironmentObject var store: Store
  let habit: Store.Habit
  @Binding var path: [Route]

  var body: some View {
    Button(action: tap) {
      HStack(spacing: 8) {
        Image(systemName: icon).font(.title3).foregroundStyle(color)
        VStack(alignment: .leading, spacing: 1) {
          Text(habit.title).lineLimit(2).foregroundStyle(habit.byHand ? .primary : .secondary)
          if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
      }
    }
    .swipeActions(edge: .trailing) {
      if habit.byHand {
        if habit.isQuit {
          Button("Slipped") { store.checkIn(habit, ["slipped": true]) }.tint(.red)
        } else {
          Button("Skip") { store.checkIn(habit, ["skip": true]) }.tint(.gray)
          if habit.minimum != nil { Button("Minimum") { store.checkIn(habit, ["minimum": true]) }.tint(.teal) }
        }
      }
    }
    .swipeActions(edge: .leading) {
      if habit.byHand, habit.state != nil { Button("Undo") { store.checkIn(habit, ["clear": true]) }.tint(.gray) }
      else if habit.byHand, habit.timer != nil, !habit.isQuit { Button("Done") { store.checkIn(habit, ["done": true]) }.tint(.green) }
    }
  }

  private func tap() {
    guard habit.byHand else { WKInterfaceDevice.current().play(.directionDown); return }
    if habit.timer != nil, !habit.isQuit { path.append(.pick(habit.slug)); return } // done already: another round
    if habit.state != nil { store.checkIn(habit, ["clear": true]); return }
    store.checkIn(habit, habit.isQuit ? ["kept": true] : ["done": true])
  }

  private var sub: String? {
    if let n = habit.entry?.note, !n.isEmpty { return n }
    if let a = habit.auto?.source { return a == "oura" ? "from Oura" : "from Health" }
    switch habit.checkin {
    case "reflection": return "on Daily reflection"
    case "next-one": return "pick tomorrow's #1"
    case "by-reflection": return "save the reflection"
    default: break
    }
    if let t = habit.timer, !habit.isQuit { return "\(t) min · timer" }
    return habit.keystone == true ? "keystone" : nil
  }
  private var icon: String {
    switch habit.state {
    case "done": return "checkmark.circle.fill"
    case "min": return "checkmark.circle"
    case "skip": return "arrow.uturn.forward.circle"
    case "miss": return habit.entry != nil ? "xmark.circle" : "circle"
    default: return "circle"
    }
  }
  private var color: Color {
    switch habit.state {
    case "done", "min": return .green
    case "miss": return habit.entry != nil ? .red : .secondary
    default: return .secondary
    }
  }
}

// A habit's timer: pick the length → it starts.
struct PickView: View {
  @EnvironmentObject var store: Store
  let habit: Store.Habit
  @Binding var path: [Route]
  var body: some View {
    List {
      if let note = habit.entry?.note { Text("Today: \(note)").font(.footnote).foregroundStyle(.secondary) }
      ForEach(habit.lengths, id: \.self) { m in
        Button {
          let c = store.start(habit, minutes: m)
          if !path.isEmpty { path.removeLast() } // back from the timer → where the habit was picked
          path.append(.timer(c.id))
        } label: {
          HStack {
            Text("\(m) min").font(.title3.monospacedDigit())
            Spacer()
            if m == habit.timer { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow) }
          }
        }
      }
    }
    .navigationTitle(habit.title)
  }
}

// A running timer. The habit on top, the ring with the time left and what counts so far; Finish = stop now and count
// the minutes so far; Discard (asks first) = nothing counts. At the end it's counted by itself.
struct TimerView: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  let id: String
  @State private var rang = false
  @State private var askDiscard = false

  var body: some View {
    if let c = store.clock(id) {
      TimelineView(.periodic(from: .now, by: 1)) { ctx in
        let total = c.end.timeIntervalSince(c.start), left = max(0, c.end.timeIntervalSince(ctx.date))
        let ran = Int((total - left) / 60), live = c.state == "running" && left > 0
        VStack(spacing: 6) {
          Text(c.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
          ZStack {
            Circle().stroke(.gray.opacity(0.3), lineWidth: 6)
            Circle().trim(from: 0, to: total > 0 ? left / total : 0).stroke(.orange, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
              if live {
                Text(timerInterval: ctx.date...c.end, countsDown: true).font(.title3.monospacedDigit().weight(.semibold)).multilineTextAlignment(.center).minimumScaleFactor(0.6)
                Text("\(ran) of \(c.minutes) min").font(.caption2).foregroundStyle(.secondary)
              } else {
                Image(systemName: c.state == "cancelled" ? "xmark" : "checkmark").font(.title2.bold()).foregroundStyle(c.state == "cancelled" ? .secondary : Color.green)
                Text(result(c, ran: ran)).font(.caption2).multilineTextAlignment(.center).foregroundStyle(.secondary)
              }
            }
            .padding(.horizontal, 12)
          }
          .frame(width: 116, height: 116)
          .layoutPriority(1)
          if live {
            HStack(spacing: 8) {
              Button("Discard") { askDiscard = true }.tint(.gray)
              Button("Finish") { store.stop(c); dismiss() }.tint(.orange)
            }
          } else {
            Button("Close") { dismiss() }
          }
        }
        .confirmationDialog("Discard this timer?", isPresented: $askDiscard, titleVisibility: .visible) {
          Button("Discard", role: .destructive) { store.cancel(c); dismiss() }
          Button("Keep going", role: .cancel) {}
        } message: {
          Text("Nothing counts. Finish counts the \(ran) min so far.")
        }
        .onChange(of: left <= 0) { _, ended in
          if ended, !rang, c.state == "running" { rang = true; WKInterfaceDevice.current().play(.success) }
        }
      }
    } else {
      Text("This timer is gone").foregroundStyle(.secondary)
    }
  }

  private func result(_ c: Store.Clock, ran: Int) -> String {
    switch c.state {
    case "cancelled": return "Discarded"
    case "stopped": return "Finished early — counted"
    default: return "\(c.minutes) min counted"
    }
  }
}
