import SwiftUI
import WidgetKit

struct IgdlEntry: TimelineEntry {
  let date: Date
}

struct IgdlProvider: TimelineProvider {
  func placeholder(in context: Context) -> IgdlEntry { IgdlEntry(date: Date()) }
  func getSnapshot(in context: Context, completion: @escaping (IgdlEntry) -> Void) {
    completion(IgdlEntry(date: Date()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<IgdlEntry>) -> Void) {
    let next = Date().addingTimeInterval(60 * 60)
    completion(Timeline(entries: [IgdlEntry(date: Date())], policy: .after(next)))
  }
}

private struct IgdlWidgetView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.down.circle.fill")
          .foregroundColor(Color(red: 1.0, green: 0.12, blue: 0.24))
        Text("IGDL").font(.headline).foregroundColor(.white)
      }
      Text("Paste a post, reel or profile link")
        .font(.caption)
        .foregroundColor(.white.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Text("Tap to download")
        .font(.caption2.weight(.semibold))
        .foregroundColor(.white.opacity(0.55))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(14)
    .widgetURL(URL(string: "igdl://home"))
    .modifier(WidgetBackground())
  }
}

private struct WidgetBackground: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 17.0, *) {
      content.containerBackground(Color(red: 0.04, green: 0.04, blue: 0.05), for: .widget)
    } else {
      content.background(Color(red: 0.04, green: 0.04, blue: 0.05))
    }
  }
}

struct IgdlWidget: Widget {
  let kind = "IgdlWidget"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: IgdlProvider()) { _ in
      IgdlWidgetView()
    }
    .configurationDisplayName("IGDL")
    .description("Open IGDL and paste an Instagram link.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
