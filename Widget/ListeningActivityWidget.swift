import ActivityKit
import AppIntents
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
          if context.state.phase == .listening {
            HStack(spacing: 6) {
              Text("Listening")
              Text(context.attributes.startedAt, style: .timer)
                .monospacedDigit()
            }
            .font(.caption).foregroundStyle(.white.opacity(0.85))
          } else {
            Text("Transcribing")
              .font(.caption).foregroundStyle(.white.opacity(0.85))
          }
        }
        Spacer()
        if context.state.phase == .listening {
          HStack(spacing: 8) {
            Button(intent: CancelDictationActivityIntent(sessionID: context.attributes.sessionID)) {
              Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .frame(width: 28, height: 28)
                .background(.white.opacity(0.2), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel dictation")

            Button(intent: StopDictationActivityIntent(sessionID: context.attributes.sessionID)) {
              Label("Finish", systemImage: "stop.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.white.opacity(0.25), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish dictation")
          }
          .foregroundStyle(.white)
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
          if context.state.phase == .listening {
            HStack(spacing: 6) {
              Text("Listening")
              Text(context.attributes.startedAt, style: .timer)
                .monospacedDigit()
            }
            .font(.headline)
          } else {
            Text("Transcribing").font(.headline)
          }
        }
        DynamicIslandExpandedRegion(.trailing) {
          if context.state.phase == .listening { Image(systemName: "mic.fill") }
        }
        DynamicIslandExpandedRegion(.bottom) {
          if context.state.phase == .listening {
            HStack(spacing: 12) {
              Button(intent: CancelDictationActivityIntent(sessionID: context.attributes.sessionID)) {
                Label("Cancel", systemImage: "xmark")
                  .font(.caption.weight(.semibold))
                  .padding(.horizontal, 12)
                  .padding(.vertical, 6)
                  .background(.secondary.opacity(0.25), in: Capsule())
              }
              .buttonStyle(.plain)

              Button(intent: StopDictationActivityIntent(sessionID: context.attributes.sessionID)) {
                Label("Finish", systemImage: "stop.fill")
                  .font(.caption.weight(.semibold))
                  .padding(.horizontal, 14)
                  .padding(.vertical, 6)
                  .background(Color.indigo, in: Capsule())
                  .foregroundStyle(.white)
              }
              .buttonStyle(.plain)
            }
          } else {
            Text("Return to your keyboard to insert the transcript.").font(.caption)
          }
        }
      } compactLeading: {
        Image(systemName: "waveform")
      } compactTrailing: {
        if context.state.phase == .listening {
          Text(context.attributes.startedAt, style: .timer)
            .monospacedDigit()
            .frame(maxWidth: 44)
        } else {
          Text("…")
        }
      } minimal: {
        Image(systemName: "waveform")
      }
      .widgetURL(URL(string: "yapperly://keyboard"))
      .keylineTint(.indigo)
    }
  }
}
