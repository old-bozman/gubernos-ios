import SwiftUI
import WidgetKit

// The watch face's complications (and Smart Stack cards): "Note" opens Gubernos straight into recording (gubernoswatch://record),
// "Protocol" opens today's protocol (gubernoswatch://protocol) — GubernosWatch/GubernosWatchApp.swift.
struct NoteEntry: TimelineEntry { let date: Date }

struct NoteProvider: TimelineProvider {
  func placeholder(in context: Context) -> NoteEntry { NoteEntry(date: Date()) }
  func getSnapshot(in context: Context, completion: @escaping (NoteEntry) -> Void) { completion(NoteEntry(date: Date())) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<NoteEntry>) -> Void) {
    completion(Timeline(entries: [NoteEntry(date: Date())], policy: .never))
  }
}

struct NoteComplicationView: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    switch family {
    case .accessoryCorner:
      Image(systemName: "mic.fill").font(.title2).widgetLabel("Note")
    case .accessoryRectangular:
      HStack {
        Image(systemName: "mic.circle.fill").font(.title).foregroundStyle(.red)
        VStack(alignment: .leading) {
          Text(Brand.name).font(.headline)
          Text("Voice note → inbox").font(.caption).foregroundStyle(.secondary)
        }
      }
    case .accessoryInline:
      Label("\(Brand.name) note", systemImage: "mic.fill")
    default:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "mic.fill").font(.title2)
      }
    }
  }
}

@main
struct GubernosWatchWidgets: WidgetBundle {
  var body: some Widget { NoteComplication(); ProtocolComplication() }
}

struct NoteComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "Note", provider: NoteProvider()) { _ in
      NoteComplicationView()
        .widgetURL(URL(string: "gubernoswatch://record"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
    .configurationDisplayName("\(Brand.name) note" as String) // a plain String: WidgetKit aborts on formatted text ("Formatted text for configurationDisplayName is not supported")
    .description("Tap to record a voice note for the inbox.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
  }
}

struct ProtocolComplicationView: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    switch family {
    case .accessoryCorner:
      Image(systemName: "checklist").font(.title2).widgetLabel("Protocol")
    case .accessoryRectangular:
      HStack {
        Image(systemName: "checklist").font(.title2)
        VStack(alignment: .leading) {
          Text("Protocol").font(.headline)
          Text("Today's habits").font(.caption).foregroundStyle(.secondary)
        }
      }
    case .accessoryInline:
      Label("Protocol", systemImage: "checklist")
    default:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "checklist").font(.title2)
      }
    }
  }
}

struct ProtocolComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "Protocol", provider: NoteProvider()) { _ in
      ProtocolComplicationView()
        .widgetURL(URL(string: "gubernoswatch://protocol"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
    .configurationDisplayName("Protocol")
    .description("Tap to check off today's habits.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
  }
}
