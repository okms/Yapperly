import SwiftUI
import YapperCore

/// Draw the same centered, rounded bars in the app, floating Mac panel and keyboard.
enum WaveformRenderer {
  static func draw(
    _ history: MicrophoneHistory,
    in context: CGContext,
    size: CGSize,
    color: CGColor = CGColor(gray: 1, alpha: 1)
  ) {
    guard size.width > 0, size.height > 0 else { return }
    let count = history.bars.count
    guard count > 0 else { return }
    let step = size.width / CGFloat(count)
    let width = min(3, step * 0.46)
    let centerY = size.height * 0.5
    let invCount = 1 / CGFloat(count)
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.setLineCap(.round)
    for (index, level) in history.bars.enumerated() {
      let position = (CGFloat(index) + 0.5) * invCount
      let x = size.width * position
      let halfSpan = max(0, (CGFloat(level) * size.height - width) * 0.5)
      // Fade the oldest samples. Keep the newest sample easy to spot at the right.
      let fade = min(1, 0.16 + position * 5)
      context.setAlpha(fade * (0.36 + min(0.64, CGFloat(level) * 2)))
      context.move(to: CGPoint(x: x, y: centerY - halfSpan))
      context.addLine(to: CGPoint(x: x, y: centerY + halfSpan))
      context.strokePath()
    }
    context.restoreGState()
  }
}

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
