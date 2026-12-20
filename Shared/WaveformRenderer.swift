import CoreGraphics
import YapperCore

/// Draw the same centered, rounded bars in the app, floating Mac panel and keyboard.
enum WaveformRenderer {
  private static let defaultColor: CGColor = {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CGColor(colorSpace: space, components: [1, 1, 1, 1]) ?? CGColor(gray: 1, alpha: 1)
  }()

  static func draw(
    _ history: MicrophoneHistory,
    in context: CGContext,
    size: CGSize,
    color: CGColor? = nil,
    heightScale: (Float) -> Float = { $0 }
  ) {
    draw(bars: history.bars, in: context, size: size, color: color, heightScale: heightScale)
  }

  static func draw(
    bars: [Float],
    in context: CGContext,
    size: CGSize,
    color: CGColor? = nil,
    fadesHistory: Bool = true,
    heightScale: (Float) -> Float = { $0 }
  ) {
    guard size.width > 0, size.height > 0 else { return }
    let count = bars.count
    guard count > 0 else { return }
    let step = size.width / CGFloat(count)
    let width = min(3, step * 0.46)
    let centerY = size.height * 0.5
    let invCount = 1 / CGFloat(count)
    context.saveGState()
    context.setStrokeColor(color ?? defaultColor)
    context.setLineWidth(width)
    context.setLineCap(.round)
    for (index, level) in bars.enumerated() {
      let position = (CGFloat(index) + 0.5) * invCount
      let x = size.width * position
      let halfSpan = max(0, (CGFloat(heightScale(level)) * size.height - width) * 0.5)
      // Fade the oldest samples. Keep the newest sample easy to spot at the right.
      let fade = fadesHistory ? min(1, 0.16 + position * 5) : 1
      context.setAlpha(fade * (0.36 + min(0.64, CGFloat(level) * 2)))
      context.move(to: CGPoint(x: x, y: centerY - halfSpan))
      context.addLine(to: CGPoint(x: x, y: centerY + halfSpan))
      context.strokePath()
    }
    context.restoreGState()
  }
}
