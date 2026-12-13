#if os(macOS)
  import AppKit
  import CoreGraphics
  import CoreText
  import ImageIO
  import QuartzCore
  import YapperCore

  extension Route {
    var label: String {
      switch self {
      case .apple: return "Apple on-device"
      case .live: return "Gemini Live"
      case .batch: return "Gemini batch"
      case .compatible: return "Custom · batch"
      case .openAILive, .openAIBatch, .xaiLive, .xaiBatch, .deepgramLive, .deepgramBatch:
        let name = provider == "xAI" ? "Grok" : provider
        return name + (isLive ? " Live" : " batch")
      }
    }
  }

  extension Options {
    var menuTitle: String { route.dictationTitle + "  —  " + model }
  }

  /// Explicit sRGB colors matching `window.colorSpace = .sRGB` so CoreGraphics and QuartzCore
  /// never allocate 272 KB ColorSync LUT transforms for calibrated/catalog system colors.
  @MainActor
  enum MacTheme {
    static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static let song = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.81, alpha: 1)
    static let songDeep = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.63, alpha: 1)
    static let songWelcomeDeep = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.65, alpha: 1)
    static let orange = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 1)
    static let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let clear = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)

    static let songCG = CGColor(srgbRed: 0.08, green: 0.12, blue: 0.81, alpha: 1)
    static let songDeepCG = CGColor(srgbRed: 0.12, green: 0.15, blue: 0.63, alpha: 1)
    static let songWelcomeDeepCG = CGColor(srgbRed: 0.12, green: 0.15, blue: 0.65, alpha: 1)
    static let orangeCG = CGColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 1)
    static let whiteCG = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let clearCG = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
    static let noticeFillCG = CGColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 0.13)

    static func whiteAlpha(_ alpha: CGFloat) -> NSColor {
      NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }

    static func whiteAlphaCG(_ alpha: CGFloat) -> CGColor {
      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func canvasCG(dark: Bool) -> CGColor {
      dark
        ? CGColor(srgbRed: 0.09, green: 0.09, blue: 0.09, alpha: 1)
        : CGColor(srgbRed: 0.967, green: 0.966, blue: 0.944, alpha: 1)
    }

    static func cardCG(dark: Bool) -> CGColor {
      dark
        ? CGColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1)
        : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static func welcomeCardCG(dark: Bool) -> CGColor {
      dark
        ? CGColor(srgbRed: 0.16, green: 0.16, blue: 0.16, alpha: 1)
        : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static func labelColor(dark: Bool) -> NSColor {
      dark
        ? NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    }

    static func secondaryLabelColor(dark: Bool) -> NSColor {
      dark
        ? NSColor(srgbRed: 0.62, green: 0.62, blue: 0.65, alpha: 1)
        : NSColor(srgbRed: 0.43, green: 0.43, blue: 0.46, alpha: 1)
    }

    static func disabledLabelColor(dark: Bool) -> NSColor {
      dark
        ? NSColor(srgbRed: 0.40, green: 0.40, blue: 0.43, alpha: 1)
        : NSColor(srgbRed: 0.64, green: 0.64, blue: 0.67, alpha: 1)
    }

    static func pillFillCG(dark: Bool, active: Bool = false) -> CGColor {
      if dark {
        return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: active ? 0.17 : 0.10)
      }
      return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: active ? 0.11 : 0.06)
    }

    static func separatorCG(dark: Bool) -> CGColor {
      dark
        ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
        : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.09)
    }

    static func windowBorderCG(dark: Bool) -> CGColor {
      dark
        ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18)
        : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.13)
    }

    static let label = NSColor(name: nil) { appearance in
      labelColor(dark: isDark(appearance))
    }

    static let secondaryLabel = NSColor(name: nil) { appearance in
      secondaryLabelColor(dark: isDark(appearance))
    }

    static let canvas = NSColor(name: nil) { appearance in
      isDark(appearance)
        ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.09, alpha: 1)
        : NSColor(srgbRed: 0.967, green: 0.966, blue: 0.944, alpha: 1)
    }

    static let card = NSColor(name: nil) { appearance in
      isDark(appearance)
        ? NSColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1)
        : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static let welcomeCard = NSColor(name: nil) { appearance in
      isDark(appearance)
        ? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.16, alpha: 1)
        : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static let ink = NSColor(name: nil) { appearance in
      isDark(appearance) ? white : song
    }

    static let noticeFill = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 0.13)
  }

  /// Pre-decoded sRGB Songbird images and crisp CoreGraphics vector icons.
  /// Avoids ColorSync ICC profile conversions, CoreUI Assets.car lookups, and CoreSVG allocations.
  @MainActor
  enum MacAssets {
    private static let srgbSpace = MacTheme.srgbSpace
    private static var songbirdCGCache: [Int: CGImage] = [:]

    static func songbirdCG(pointSize: CGFloat) -> CGImage? {
      let key = Int(pointSize.rounded())
      if let cached = songbirdCGCache[key] { return cached }
      let px = max(16, Int((pointSize * 2).rounded()))
      let sourceCG: CGImage? = {
        if let url = Bundle.main.url(forResource: "Songbird", withExtension: "png"),
          let src = CGImageSourceCreateWithURL(url as CFURL, nil)
        {
          let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: px,
          ]
          return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }
        var proposed = NSRect(origin: .zero, size: NSSize(width: px, height: px))
        return NSImage(named: NSImage.Name("Songbird"))?.cgImage(
          forProposedRect: &proposed, context: nil, hints: nil)
      }()
      guard let cg = sourceCG,
        let ctx = CGContext(
          data: nil,
          width: px,
          height: px,
          bitsPerComponent: 8,
          bytesPerRow: px * 4,
          space: srgbSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      ctx.interpolationQuality = .high
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: px, height: px))
      guard let decoded = ctx.makeImage() else { return nil }
      songbirdCGCache[key] = decoded
      return decoded
    }

    static func songbird(pointSize: CGFloat) -> NSImage {
      let targetSize = NSSize(width: pointSize, height: pointSize)
      guard let cg = songbirdCG(pointSize: pointSize) else { return NSImage(size: targetSize) }
      return NSImage(cgImage: cg, size: targetSize)
    }

    static func clearImageCache() {
      songbirdCGCache.removeAll(keepingCapacity: false)
    }

    private static func drawIconCG(
      size: CGFloat, _ body: (CGContext, CGFloat) -> Void
    ) -> CGImage? {
      let px = Int((size * 2).rounded())
      guard
        let ctx = CGContext(
          data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
          space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      ctx.scaleBy(x: 2, y: 2)
      ctx.setAllowsAntialiasing(true)
      ctx.setShouldAntialias(true)
      body(ctx, size)
      return ctx.makeImage()
    }

    private static func drawIcon(
      size: CGFloat, _ body: (CGContext, CGFloat) -> Void
    ) -> NSImage {
      let targetSize = NSSize(width: size, height: size)
      guard let cg = drawIconCG(size: size, body) else { return NSImage(size: targetSize) }
      return NSImage(cgImage: cg, size: targetSize)
    }

    enum StatusIconKind { case mic, waveform, active }

    /// Draws the status bar icon directly into a CoreGraphics context in the context's native
    /// color space, avoiding `NSStatusBarButtonCell` ColorSync LUT allocations.
    static func drawStatusIcon(
      _ kind: StatusIconKind, in ctx: CGContext, rect: CGRect, fillColor: CGColor
    ) {
      let s: CGFloat = 18
      let ox = (rect.width - s) / 2 + rect.origin.x
      let oy = (rect.height - s) / 2 + rect.origin.y
      ctx.saveGState()
      ctx.translateBy(x: ox, y: oy)
      ctx.setAllowsAntialiasing(true)
      ctx.setShouldAntialias(true)
      ctx.setFillColor(fillColor)
      ctx.setStrokeColor(fillColor)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      switch kind {
      case .mic:
        let capsule = CGRect(x: 6.5, y: 6.5, width: 5, height: 8.5)
        ctx.addPath(CGPath(roundedRect: capsule, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.fillPath()
        ctx.setLineWidth(1.5)
        ctx.addArc(
          center: CGPoint(x: s / 2, y: 8.8), radius: 4.5, startAngle: .pi, endAngle: 0,
          clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: s / 2, y: 4.3))
        ctx.addLine(to: CGPoint(x: s / 2, y: 2.2))
        ctx.move(to: CGPoint(x: 6.2, y: 2.2))
        ctx.addLine(to: CGPoint(x: 11.8, y: 2.2))
        ctx.strokePath()
      case .waveform:
        let heights: [CGFloat] = [4.5, 9.5, 13.5, 7.5, 11.0, 5.0]
        let barW: CGFloat = 1.6
        let spacing: CGFloat = 2.6
        let totalW = CGFloat(heights.count - 1) * spacing + barW
        let startX = (s - totalW) / 2
        for (idx, h) in heights.enumerated() {
          let r = CGRect(
            x: startX + CGFloat(idx) * spacing, y: (s - h) / 2, width: barW, height: h)
          ctx.addPath(CGPath(roundedRect: r, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
          ctx.fillPath()
        }
      case .active:
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: CGRect(x: 2.2, y: 2.2, width: 13.6, height: 13.6))
        ctx.fillEllipse(in: CGRect(x: 5.5, y: 5.5, width: 7, height: 7))
      }
      ctx.restoreGState()
    }

    static func glyphEllipsisCG(size: CGFloat = 18, color: CGColor) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: CGRect(x: 1.5, y: 1.5, width: s - 3, height: s - 3))
        let r: CGFloat = 1.25
        for dx in [-4.0, 0.0, 4.0] as [CGFloat] {
          ctx.fillEllipse(
            in: CGRect(x: s / 2 + dx - r, y: s / 2 - r, width: r * 2, height: r * 2))
        }
      }
    }

    static func glyphSlidersCG(size: CGFloat = 18, color: CGColor) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        let rows: [(CGFloat, CGFloat)] = [(4.5, 6.5), (9.0, 12.0), (13.5, 7.5)]
        for (y, knobX) in rows {
          ctx.move(to: CGPoint(x: 2.5, y: y))
          ctx.addLine(to: CGPoint(x: s - 2.5, y: y))
          ctx.strokePath()
          ctx.fillEllipse(in: CGRect(x: knobX - 1.7, y: y - 1.7, width: 3.4, height: 3.4))
        }
      }
    }

    static func glyphXCG(size: CGFloat = 14, color: CGColor = MacTheme.whiteCG) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        let pad: CGFloat = s * 0.25
        ctx.move(to: CGPoint(x: pad, y: pad))
        ctx.addLine(to: CGPoint(x: s - pad, y: s - pad))
        ctx.move(to: CGPoint(x: s - pad, y: pad))
        ctx.addLine(to: CGPoint(x: pad, y: s - pad))
        ctx.strokePath()
      }
    }

    static func glyphCircleX(size: CGFloat = 22, color: CGColor = MacTheme.whiteCG) -> NSImage {
      drawIcon(size: size) { ctx, s in
        ctx.setFillColor(MacTheme.whiteAlphaCG(0.24))
        ctx.fillEllipse(in: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        let pad: CGFloat = s * 0.32
        ctx.move(to: CGPoint(x: pad, y: pad))
        ctx.addLine(to: CGPoint(x: s - pad, y: s - pad))
        ctx.move(to: CGPoint(x: s - pad, y: pad))
        ctx.addLine(to: CGPoint(x: pad, y: s - pad))
        ctx.strokePath()
      }
    }

    static func glyphStopSquareCG(size: CGFloat = 12, color: CGColor = MacTheme.whiteCG) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setFillColor(color)
        let inset: CGFloat = s * 0.14
        let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
      }
    }

    static func glyphStopSquare(size: CGFloat = 12, color: CGColor = MacTheme.whiteCG) -> NSImage {
      let target = NSSize(width: size, height: size)
      guard let cg = glyphStopSquareCG(size: size, color: color) else { return NSImage(size: target) }
      return NSImage(cgImage: cg, size: target)
    }

    static func glyphMicCG(size: CGFloat = 15, color: CGColor = MacTheme.songCG) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineCap(.round)
        let capsule = CGRect(x: s * 0.34, y: s * 0.36, width: s * 0.32, height: s * 0.52)
        ctx.addPath(
          CGPath(
            roundedRect: capsule, cornerWidth: capsule.width / 2, cornerHeight: capsule.width / 2,
            transform: nil))
        ctx.fillPath()
        ctx.setLineWidth(1.4)
        ctx.addArc(
          center: CGPoint(x: s / 2, y: s * 0.5), radius: s * 0.28, startAngle: .pi, endAngle: 0,
          clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: s / 2, y: s * 0.22))
        ctx.addLine(to: CGPoint(x: s / 2, y: s * 0.08))
        ctx.move(to: CGPoint(x: s * 0.32, y: s * 0.08))
        ctx.addLine(to: CGPoint(x: s * 0.68, y: s * 0.08))
        ctx.strokePath()
      }
    }

    static func glyphKeyCG(size: CGFloat = 15, color: CGColor = MacTheme.songCG) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.strokeEllipse(in: CGRect(x: s * 0.12, y: s * 0.28, width: s * 0.42, height: s * 0.42))
        ctx.move(to: CGPoint(x: s * 0.54, y: s * 0.49))
        ctx.addLine(to: CGPoint(x: s * 0.88, y: s * 0.49))
        ctx.move(to: CGPoint(x: s * 0.72, y: s * 0.49))
        ctx.addLine(to: CGPoint(x: s * 0.72, y: s * 0.32))
        ctx.move(to: CGPoint(x: s * 0.86, y: s * 0.49))
        ctx.addLine(to: CGPoint(x: s * 0.86, y: s * 0.32))
        ctx.strokePath()
      }
    }

    static func glyphGearCG(size: CGFloat = 15, color: CGColor = MacTheme.songCG) -> CGImage? {
      drawIconCG(size: size) { ctx, s in
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: s * 0.22, y: s * 0.22, width: s * 0.56, height: s * 0.56))
        ctx.strokeEllipse(in: CGRect(x: s * 0.38, y: s * 0.38, width: s * 0.24, height: s * 0.24))
      }
    }

    static func gradientCG(colors: [CGColor]) -> CGImage? {
      let size = 32
      guard
        let ctx = CGContext(
          data: nil,
          width: size,
          height: size,
          bitsPerComponent: 8,
          bytesPerRow: size * 4,
          space: MacTheme.srgbSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let gradient = CGGradient(
          colorsSpace: MacTheme.srgbSpace,
          colors: colors as CFArray,
          locations: [0, 1])
      else { return nil }
      ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: CGFloat(size)),
        end: CGPoint(x: CGFloat(size), y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
      return ctx.makeImage()
    }
  }

  /// Pure CoreGraphics scrolling microphone waveform view for macOS.
  final class MacWaveformView: NSView {
    var history = MicrophoneHistory() {
      didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
      guard let ctx = NSGraphicsContext.current?.cgContext else { return }
      ctx.setFillColor(MacTheme.whiteCG)
      WaveformRenderer.draw(history, in: ctx, size: bounds.size)
    }
  }

  /// Blue diagonal gradient card backed by a tiny 32×32 sRGB `CGImage` set directly on
  /// `layer.contents` (GPU-scaled, zero 1.25 MiB `IOSurface` backing store, zero `CAGradientLayer`).
  final class MacGradientView: NSView {
    private static var cache: [String: CGImage] = [:]

    private static func gradientImage(colors: [CGColor]) -> CGImage? {
      let key = colors.compactMap(\.components).flatMap { $0 }.map { String(format: "%.3f", $0) }
        .joined(separator: ",")
      if let hit = cache[key] { return hit }
      guard let img = MacAssets.gradientCG(colors: colors) else { return nil }
      cache[key] = img
      return img
    }

    init(cornerRadius: CGFloat, colors: [NSColor] = [MacTheme.song, MacTheme.songDeep]) {
      let cgColors = colors.map { ($0.usingColorSpace(.sRGB) ?? $0).cgColor }
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = cornerRadius
      layer?.masksToBounds = true
      layer?.contentsGravity = .resize
      layer?.contents = Self.gradientImage(colors: cgColors)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }

  /// Rounded card view that tracks Light / Dark appearance changes using explicit sRGB CGColors.
  final class MacCardView: NSView {
    private let fillResolver: (Bool) -> CGColor
    private let borderResolver: ((Bool) -> CGColor)?
    private let cornerRadius: CGFloat

    init(fillColor: NSColor, cornerRadius: CGFloat, borderColor: NSColor? = nil) {
      self.cornerRadius = cornerRadius
      self.fillResolver = { _ in
        (fillColor.usingColorSpace(.sRGB) ?? fillColor).cgColor
      }
      self.borderResolver = borderColor.map { color in
        { _ in (color.usingColorSpace(.sRGB) ?? color).cgColor }
      }
      super.init(frame: .zero)
      setupLayer()
    }

    init(
      cornerRadius: CGFloat,
      fill: @escaping (Bool) -> CGColor,
      border: ((Bool) -> CGColor)? = nil
    ) {
      self.cornerRadius = cornerRadius
      self.fillResolver = fill
      self.borderResolver = border
      super.init(frame: .zero)
      setupLayer()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayer() {
      wantsLayer = true
      layer?.cornerRadius = cornerRadius
      layer?.masksToBounds = true
      updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors()
    }

    private func updateColors() {
      let dark = MacTheme.isDark(effectiveAppearance)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = fillResolver(dark)
        if let borderResolver {
          layer?.borderColor = borderResolver(dark)
          layer?.borderWidth = 1
        }
      }
    }
  }

  /// Lightweight CoreGraphics spinner (avoids `NSProgressIndicator` pulling in SwiftUI/DesignLibrary).
  final class MacSpinnerView: NSView {
    private var angle: CGFloat = 0
    private var animTask: Task<Void, Never>?
    private let strokeColor: CGColor

    init(color: CGColor = MacTheme.songCG) {
      self.strokeColor = color
      super.init(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }

    func startAnimating() {
      guard animTask == nil else { return }
      animTask = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(33))
          guard !Task.isCancelled, let self else { break }
          self.angle -= .pi / 15
          self.needsDisplay = true
        }
      }
    }

    func stopAnimating() {
      animTask?.cancel()
      animTask = nil
    }

    deinit {
      animTask?.cancel()
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let ctx = NSGraphicsContext.current?.cgContext else { return }
      ctx.setStrokeColor(strokeColor)
      ctx.setLineWidth(1.8)
      ctx.setLineCap(.round)
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      let r = min(bounds.width, bounds.height) / 2 - 2
      ctx.addArc(
        center: center, radius: r, startAngle: angle, endAngle: angle + .pi * 1.4,
        clockwise: false)
      ctx.strokePath()
    }
  }

  /// Zero-constraint, zero-NSButton clickable view using pure CALayer/CoreGraphics.
  /// Avoids `NSButton` (`DesignLibrary`/`SwiftUI`), `CoreAutoLayout`, and extra `CABackingStore`s.
  @MainActor
  final class MacClickButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled = true {
      didSet {
        if oldValue != isEnabled { updateVisuals() }
      }
    }
    var title: String = "" {
      didSet {
        if oldValue != title {
          setAccessibilityLabel(accessibilityText ?? title)
          updateTextLayer()
        }
      }
    }
    var cgIcon: CGImage? {
      didSet { updateIconLayer() }
    }
    var iconPointSize: CGFloat = 16 {
      didSet { layoutSublayers() }
    }
    var accessibilityText: String? {
      didSet { setAccessibilityLabel(accessibilityText ?? title) }
    }

    private let font: NSFont
    private let alignment: NSTextAlignment
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat
    private let fillResolver: ((Bool, Bool) -> CGColor)?
    private let textColorResolver: ((Bool, Bool) -> NSColor)?
    private let iconResolver: ((Bool) -> CGImage?)?
    private var iconLayer: CALayer?
    private var textLayer: CATextLayer?
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    init(
      title: String = "",
      font: NSFont = .systemFont(ofSize: 13),
      textColor: ((Bool, Bool) -> NSColor)? = nil,
      fill: ((Bool, Bool) -> CGColor)? = nil,
      cornerRadius: CGFloat = 0,
      horizontalPadding: CGFloat = 0,
      verticalPadding: CGFloat = 0,
      alignment: NSTextAlignment = .center,
      image: NSImage? = nil,
      cgIcon: CGImage? = nil,
      iconPointSize: CGFloat = 16,
      iconResolver: ((Bool) -> CGImage?)? = nil,
      useAutoLayout: Bool = false,
      onClick: (() -> Void)? = nil
    ) {
      self.title = title
      self.font = font
      self.alignment = alignment
      self.horizontalPadding = horizontalPadding
      self.verticalPadding = verticalPadding
      self.fillResolver = fill
      self.textColorResolver = textColor
      self.iconResolver = iconResolver
      self.iconPointSize = iconPointSize
      self.onClick = onClick
      if let cgIcon {
        self.cgIcon = cgIcon
      } else if let image {
        var r = NSRect(origin: .zero, size: image.size)
        self.cgIcon = image.cgImage(forProposedRect: &r, context: nil, hints: nil)
        self.iconPointSize = max(image.size.width, image.size.height)
      }
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = !useAutoLayout
      wantsLayer = true
      layer?.cornerRadius = cornerRadius
      layer?.masksToBounds = cornerRadius > 0
      setAccessibilityRole(.button)
      setAccessibilityLabel(title)
      updateVisuals()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var mouseDownCanMoveWindow: Bool { false }
    override var isOpaque: Bool { false }

    func measuredSize() -> NSSize {
      guard !title.isEmpty else { return NSSize(width: iconPointSize, height: iconPointSize) }
      let sz = MacTextMeasure.singleLine(title, font: font)
      return NSSize(
        width: sz.width + horizontalPadding * 2,
        height: sz.height + verticalPadding * 2)
    }

    override func layout() {
      super.layout()
      layoutSublayers()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self,
        userInfo: nil)
      addTrackingArea(area)
      trackingAreaRef = area
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateVisuals()
    }

    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      updateVisuals()
    }

    override func mouseExited(with event: NSEvent) {
      isHovered = false
      isPressed = false
      updateVisuals()
    }

    override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      isPressed = true
      updateVisuals()
    }

    override func mouseUp(with event: NSEvent) {
      guard isEnabled else { return }
      let wasPressed = isPressed
      isPressed = false
      updateVisuals()
      if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
        onClick?()
      }
    }

    override func keyDown(with event: NSEvent) {
      if isEnabled, event.keyCode == 49 || event.keyCode == 36 {
        onClick?()
      } else {
        super.keyDown(with: event)
      }
    }

    override func accessibilityLabel() -> String? {
      accessibilityText ?? title
    }

    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      onClick?()
      return true
    }

    func updateVisuals() {
      let dark = MacTheme.isDark(effectiveAppearance)
      let active = isEnabled && (isPressed || isHovered)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if let fillResolver {
        layer?.backgroundColor = fillResolver(dark, active)
      }
      CATransaction.commit()
      if let iconResolver {
        cgIcon = iconResolver(dark)
      } else {
        updateIconLayer()
      }
      updateTextLayer()
      alphaValue = isEnabled ? (isPressed ? 0.82 : 1.0) : 0.45
    }

    private func updateTextLayer() {
      if title.isEmpty {
        textLayer?.removeFromSuperlayer()
        textLayer = nil
        return
      }
      let tl: CATextLayer
      if let existing = textLayer {
        tl = existing
      } else {
        let created = CATextLayer()
        created.font = font
        created.fontSize = font.pointSize
        created.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        created.alignmentMode =
          switch alignment {
          case .left: .left
          case .right: .right
          default: .center
          }
        layer?.addSublayer(created)
        textLayer = created
        tl = created
      }
      let dark = MacTheme.isDark(effectiveAppearance)
      let color = textColorResolver?(dark, isEnabled) ?? MacTheme.labelColor(dark: dark)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      tl.string = title
      tl.foregroundColor = color.cgColor
      layoutTextLayer()
      CATransaction.commit()
    }

    private func updateIconLayer() {
      if let cgIcon {
        let il: CALayer
        if let existing = iconLayer {
          il = existing
        } else {
          let created = CALayer()
          created.contentsGravity = .resizeAspect
          layer?.addSublayer(created)
          iconLayer = created
          il = created
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        il.contents = cgIcon
        layoutIconLayer()
        CATransaction.commit()
      } else {
        iconLayer?.removeFromSuperlayer()
        iconLayer = nil
      }
    }

    private func layoutSublayers() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layoutIconLayer()
      layoutTextLayer()
      CATransaction.commit()
    }

    private func layoutIconLayer() {
      guard let il = iconLayer else { return }
      let s = iconPointSize
      il.frame = CGRect(
        x: round((bounds.width - s) / 2),
        y: round((bounds.height - s) / 2),
        width: s,
        height: s)
    }

    private func layoutTextLayer() {
      guard let tl = textLayer, !title.isEmpty else { return }
      let sz = MacTextMeasure.singleLine(title, font: font)
      let h = sz.height
      let y = round((bounds.height - h) / 2)
      let w = max(0, bounds.width - horizontalPadding * 2)
      tl.frame = CGRect(x: horizontalPadding, y: y, width: w, height: h)
    }
  }

  /// Pure CoreText text measurement avoiding `UIFoundation` / `NSStringDrawing` initialization at launch.
  @MainActor
  enum MacTextMeasure {
    static func singleLine(_ text: String, font: NSFont) -> CGSize {
      let ctFont = font as CTFont
      if text.isEmpty {
        return CGSize(width: 0, height: ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont)))
      }
      let attrs: [CFString: Any] = [kCTFontAttributeName: ctFont]
      let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
      let line = CTLineCreateWithAttributedString(attrStr)
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      var leading: CGFloat = 0
      let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
      return CGSize(width: ceil(width + 2), height: ceil(ascent + descent + leading + 1))
    }

    static func wrapped(_ text: String, font: NSFont, maxWidth: CGFloat) -> CGSize {
      let ctFont = font as CTFont
      if text.isEmpty {
        return CGSize(width: 0, height: ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont)))
      }
      let attrs: [CFString: Any] = [kCTFontAttributeName: ctFont]
      let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
      let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
      let fit = CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter, CFRange(location: 0, length: 0), nil,
        CGSize(width: max(1, maxWidth), height: 400), nil)
      return CGSize(width: ceil(fit.width), height: ceil(fit.height + 2))
    }
  }

  /// Pure CALayer sRGB traffic light controls (Close, Minimize, Zoom) for the borderless window.
  /// Zero `NSStackView`, zero `NSLayoutConstraint`, zero `CABackingStore` at launch.
  @MainActor
  final class MacTrafficLightsView: NSView {
    final class CloseAXProxy: NSView {
      var onClose: (() -> Void)?
      override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close")
      }
      required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
      override var mouseDownCanMoveWindow: Bool { false }
      override func accessibilityPerformPress() -> Bool {
        onClose?()
        return true
      }
    }

    let closeProxy = CloseAXProxy(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
    private let dotLayers: [CALayer]
    private var hovered = false
    private var pressedIndex: Int?
    private var trackingAreaRef: NSTrackingArea?
    private let actions: [() -> Void]

    init(
      onClose: @escaping () -> Void,
      onMinimize: @escaping () -> Void,
      onZoom: @escaping () -> Void
    ) {
      self.actions = [onClose, onMinimize, onZoom]
      var layers = [CALayer]()
      for i in 0..<3 {
        let dot = CALayer()
        dot.frame = CGRect(x: CGFloat(i) * 20, y: 0, width: 12, height: 12)
        dot.cornerRadius = 6
        dot.borderWidth = 0.5
        dot.borderColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14)
        layers.append(dot)
      }
      self.dotLayers = layers
      super.init(frame: NSRect(x: 0, y: 0, width: 52, height: 12))
      wantsLayer = true
      for dot in dotLayers { layer?.addSublayer(dot) }
      closeProxy.onClose = onClose
      addSubview(closeProxy)
      refreshColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
      let area = NSTrackingArea(
        rect: bounds.insetBy(dx: -4, dy: -4),
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil)
      addTrackingArea(area)
      trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      pressedIndex = nil
      refreshColors()
    }

    private func hitDot(_ event: NSEvent) -> Int? {
      let pt = convert(event.locationInWindow, from: nil)
      for (i, dot) in dotLayers.enumerated() where dot.frame.insetBy(dx: -2, dy: -2).contains(pt) {
        return i
      }
      return nil
    }

    override func mouseDown(with event: NSEvent) {
      pressedIndex = hitDot(event)
      refreshColors()
    }

    override func mouseUp(with event: NSEvent) {
      let idx = pressedIndex
      pressedIndex = nil
      refreshColors()
      if let idx, hitDot(event) == idx {
        actions[idx]()
      }
    }

    func refreshKeyState() {
      refreshColors()
    }

    private func refreshColors() {
      let isKey = window?.isKeyWindow ?? true
      let fills: [CGColor] = [
        pressedIndex == 0
          ? CGColor(srgbRed: 0.80, green: 0.25, blue: 0.22, alpha: 1)
          : CGColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 1),
        pressedIndex == 1
          ? CGColor(srgbRed: 0.82, green: 0.60, blue: 0.12, alpha: 1)
          : CGColor(srgbRed: 1.0, green: 0.74, blue: 0.18, alpha: 1),
        pressedIndex == 2
          ? CGColor(srgbRed: 0.12, green: 0.65, blue: 0.20, alpha: 1)
          : CGColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1),
      ]
      let inactive = CGColor(srgbRed: 0.72, green: 0.72, blue: 0.74, alpha: 0.55)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for (i, dot) in dotLayers.enumerated() {
        dot.backgroundColor = (!isKey && !hovered) ? inactive : fills[i]
      }
      CATransaction.commit()
    }
  }

  /// Shared language formatting & available locale catalog for Mac Welcome and Preferences.
  enum MacLanguageHelper {
    static let pinned = ["nb-NO", "en-US"]

    static let allLocales: [String] = {
      let set = Set(
        Locale.availableIdentifiers.compactMap { identifier -> String? in
          let language = Locale(identifier: identifier).language
          guard let code = language.languageCode?.identifier, code.count == 2,
            let region = language.region?.identifier, region.count == 2
          else { return nil }
          return code + "-" + region
        })
      return set.sorted {
        displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending
      }
    }()

    static func shortName(_ id: String) -> String {
      let locale = Locale.current
      switch id {
      case "nb-NO": return locale.localizedString(forLanguageCode: "nb") ?? "Norwegian Bokmål"
      case "en-US": return locale.localizedString(forLanguageCode: "en") ?? "English"
      default: return locale.localizedString(forIdentifier: id) ?? id
      }
    }

    static func displayName(_ id: String) -> String {
      Locale.current.localizedString(forIdentifier: id) ?? id
    }

    static func summary(_ selection: [String], onDevice: Bool) -> String {
      guard let first = selection.first else { return "Auto" }
      if onDevice { return shortName(first) }
      return selection.map(shortName).joined(separator: " + ")
    }
  }

  /// Helper factory for crisp, non-editable AppKit labels using explicit sRGB colors.
  @MainActor
  func makeMacLabel(
    _ text: String = "",
    font: NSFont = .systemFont(ofSize: 13),
    color: NSColor = MacTheme.label,
    wrapping: Bool = false,
    useAutoLayout: Bool = true
  ) -> NSTextField {
    let field =
      wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    field.isEditable = false
    field.isSelectable = false
    field.drawsBackground = false
    field.isBezeled = false
    field.translatesAutoresizingMaskIntoConstraints = !useAutoLayout
    if wrapping {
      field.lineBreakMode = .byWordWrapping
      field.maximumNumberOfLines = 0
      if useAutoLayout {
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      }
    }
    return field
  }
#endif
