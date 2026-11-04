import AppIntents
import SwiftUI
import WidgetKit

// "+ Add to Gubernos" outside the app: a home-screen / lock-screen widget and a Control Center / lock-screen / Action button
// control. Each opens the app straight into quick add (gubernos://add). The widget shows Today / Inbox counts the app last
// sent through the App Group (Shared/AppGroup.swift; only the same day's). The habits widget asks the Mac itself
// (HabitsWidget.swift).
// AICODE-NOTE: the views are static, so they are .unredacted(): iOS's placeholder (shown while it has no render from the
// extension, e.g. once the extension's own 7-day profile has expired) looks like the widget instead of a grey skeleton.
// The extension is signed with its own profile (app.gubernos.widget) that can expire days before the app's.
@main
struct GubernosWidgets: WidgetBundle {
  var body: some Widget {
    AddWidget()
    AddControl()
    ProtocolWidget()
    ProtocolControl()
    HabitsWidget()
  }
}

struct AddEntry: TimelineEntry {
  let date: Date
  var counts: AppGroup.Counts? = nil
  // the counts if they are from this entry's day (after midnight yesterday's Today means nothing)
  var fresh: AppGroup.Counts? { counts.flatMap { Calendar.current.isDate($0.at, inSameDayAs: date) ? $0 : nil } }
}

// The app reloads it when the counts change (op "counts"); one more entry at midnight drops yesterday's.
struct AddProvider: TimelineProvider {
  func placeholder(in context: Context) -> AddEntry { AddEntry(date: .now) }
  func getSnapshot(in context: Context, completion: @escaping (AddEntry) -> Void) { completion(AddEntry(date: .now, counts: AppGroup.counts)) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<AddEntry>) -> Void) {
    let c = AppGroup.counts, midnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
    completion(Timeline(entries: [AddEntry(date: .now, counts: c), AddEntry(date: midnight, counts: c)], policy: .never))
  }
}

struct AddWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: AddEntry
  var body: some View {
    let c = entry.fresh
    switch family {
    case .accessoryCircular:
      ZStack { AccessoryWidgetBackground(); Image(systemName: "plus").font(.title2.weight(.bold)) }
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 1) {
        Label("Add to \(Brand.name)", systemImage: "plus.circle.fill").font(.headline)
        if let c { Text("\(c.today) today · \(c.inbox) inbox").font(.caption) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    default:
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top) {
          Image(systemName: "plus.circle.fill").font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
          Spacer(minLength: 0)
          if let c {
            VStack(alignment: .trailing, spacing: 0) {
              Text("\(c.today)").font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(.white)
              Text(c.overdue > 0 ? "today · \(c.overdue) late" : "today").font(.caption2).foregroundStyle(.white.opacity(0.85))
              if c.inbox > 0 { Text("\(c.inbox) inbox").font(.caption2).foregroundStyle(.white.opacity(0.85)) }
            }
          }
        }
        Spacer(minLength: 0)
        Text("Add to").font(.caption).foregroundStyle(.white.opacity(0.85))
        Text(Brand.name).font(.title2.weight(.heavy)).foregroundStyle(.white)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
  }
}

struct AddWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "Add", provider: AddProvider()) { entry in
      AddWidgetView(entry: entry)
        .unredacted()
        .widgetURL(URL(string: "gubernos://add"))
        .containerBackground(for: .widget) { Color(red: 0.898, green: 0.216, blue: 0.169) }
    }
    .configurationDisplayName("Add to \(Brand.name)" as String) // a plain String: WidgetKit aborts on formatted text ("Formatted text for configurationDisplayName is not supported")
    .description("Opens quick add; shows what's on today and in the inbox.")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
  }
}

struct AddControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "AddControl") {
      ControlWidgetButton(action: OpenURLIntent(URL(string: "gubernos://add")!)) {
        Label("Add to \(Brand.name)", systemImage: "plus.circle")
      }
    }
    .displayName("Add to \(Brand.name)")
    .description("Opens quick add.")
  }
}

// The Protocol screen (AM / PM, habits) in one tap: a widget and a control (gubernos://protocol). Counts: the habits widget.
struct ProtocolWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "Protocol", provider: AddProvider()) { _ in
      ProtocolWidgetView()
        .unredacted()
        .widgetURL(URL(string: "gubernos://protocol"))
        .containerBackground(for: .widget) { Color(red: 0.12, green: 0.12, blue: 0.14) }
    }
    .configurationDisplayName("\(Brand.name) Protocol" as String) // a plain String: WidgetKit aborts on formatted text ("Formatted text for configurationDisplayName is not supported")
    .description("Opens your AM / PM protocol and habits.")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
  }
}

struct ProtocolWidgetView: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    switch family {
    case .accessoryCircular:
      ZStack { AccessoryWidgetBackground(); Image(systemName: "sunrise.fill").font(.title2) }
    case .accessoryRectangular:
      Label("Protocol", systemImage: "sunrise.fill").font(.headline)
    default:
      VStack(alignment: .leading, spacing: 6) {
        Image(systemName: "sunrise.fill").font(.system(size: 32, weight: .semibold)).foregroundStyle(.orange)
        Spacer(minLength: 0)
        Text("AM · PM").font(.caption).foregroundStyle(.white.opacity(0.75))
        Text("Protocol").font(.title3.weight(.heavy)).foregroundStyle(.white)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
  }
}

struct ProtocolControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "ProtocolControl") {
      ControlWidgetButton(action: OpenURLIntent(URL(string: "gubernos://protocol")!)) {
        Label("Protocol", systemImage: "sunrise")
      }
    }
    .displayName("\(Brand.name) Protocol")
    .description("Opens your AM / PM protocol.")
  }
}
