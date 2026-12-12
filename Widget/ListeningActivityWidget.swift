import ActivityKit
import SwiftUI
import WidgetKit

@main struct YapperlyListeningActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
      HStack(spacing: 12) {
        Image(systemName: context.state.phase == .listening ? "waveform" : "ellipsis.bubble")
          .font(.title2).foregroundStyle(.white)
        VStack(alignment: .leading, spacing: 3) {
          Text("Yapperly").font(.headline)
          Text(context.state.phase == .listening ? "Listening" : "Transcribing")
            .font(.caption).foregroundStyle(.white.opacity(0.85))
        }
        Spacer()
        if context.state.phase == .listening {
          Image(systemName: "mic.fill").foregroundStyle(.white)
        }
      }
      .padding(.horizontal, 16).padding(.vertical, 12)
      .activityBackgroundTint(Color.indigo)
      .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: context.state.phase == .listening ? "waveform" : "ellipsis.bubble")
        }
        DynamicIslandExpandedRegion(.center) {
          Text(context.state.phase == .listening ? "Yapperly is listening" : "Transcribing")
        }
        DynamicIslandExpandedRegion(.trailing) {
          if context.state.phase == .listening { Image(systemName: "mic.fill") }
        }
        DynamicIslandExpandedRegion(.bottom) {
          Text("Return to your keyboard to insert the transcript.").font(.caption)
        }
      } compactLeading: {
        Image(systemName: "waveform")
      } compactTrailing: {
        Text(context.state.phase == .listening ? "On" : "…")
      } minimal: {
        Image(systemName: "waveform")
      }
      .widgetURL(URL(string: "yapperly://keyboard"))
      .keylineTint(.indigo)
    }
  }
}
