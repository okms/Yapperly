import SwiftUI
import YapperCore

/// Draw the same centered, rounded bars in the app, floating Mac panel and keyboard.
enum WaveformRenderer {
  static func draw(_ history: MicrophoneHistory, in context: CGContext, size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let step = size.width / CGFloat(history.bars.count)
    let width = min(3, step * 0.46)
    context.saveGState()
    for (index, level) in history.bars.enumerated() {
      let position = (CGFloat(index) + 0.5) / CGFloat(history.bars.count)
      let height = max(width, CGFloat(level) * size.height)
      let rect = CGRect(x: size.width * position - width / 2, y: (size.height - height) / 2,
        width: width, height: height)
      // Fade the oldest samples. Keep the newest sample easy to spot at the right.
      let fade = min(1, 0.16 + position * 5)
      context.setAlpha(fade * (0.36 + min(0.64, CGFloat(level) * 2)))
      context.addPath(CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
      context.fillPath()
    }
    context.restoreGState()
  }
}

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
