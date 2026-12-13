import SwiftUI
import YapperCore

struct MicrophoneWaveform: View {
  static let empty = MicrophoneHistory()
  let history: MicrophoneHistory

  var body: some View {
    Canvas { graphics, size in
      graphics.withCGContext { context in
        WaveformRenderer.draw(history, in: context, size: size)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
