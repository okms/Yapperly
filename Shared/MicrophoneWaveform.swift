import SwiftUI
import YapperCore

struct MicrophoneWaveform: View {
  let history: MicrophoneHistory

  var body: some View {
    Canvas { graphics, size in
      graphics.withCGContext { context in
        context.setFillColor(gray: 1, alpha: 1)
        WaveformRenderer.draw(history, in: context, size: size)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
