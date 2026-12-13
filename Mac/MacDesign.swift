#if os(macOS)
  import AppKit
  import CoreGraphics
  import ImageIO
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

  @MainActor
  enum MacTheme {
    static let song = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.81, alpha: 1)
    static let songDeep = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.63, alpha: 1)
    static let songWelcomeDeep = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.65, alpha: 1)
    static let orange = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 1)

    static let canvas = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.09, green: 0.09, blue: 0.09, alpha: 1)
      }
      return NSColor(srgbRed: 0.967, green: 0.966, blue: 0.944, alpha: 1)
    }

    static let card = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1)
      }
      return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static let welcomeCard = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.16, green: 0.16, blue: 0.16, alpha: 1)
      }
      return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    static let ink = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return .white
      }
      return song
    }

    static let noticeFill = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 0.13)
  }

  /// Pre-decoded sRGB Songbird images and crisp CoreGraphics vector icons.
  /// Avoids ColorSync ICC profile conversions and CoreSVG / SF Symbol LUT allocations on launch.
  @MainActor
  enum MacAssets {
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static var songbirdCache: [Int: NSImage] = [:]

    static func songbird(pointSize: CGFloat) -> NSImage {
      let key = Int(pointSize.rounded())
      if let cached = songbirdCache[key] { return cached }
      let px = max(16, Int((pointSize * 2).rounded()))
      let targetSize = NSSize(width: pointSize, height: pointSize)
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
      else {
        return NSImage(size: targetSize)
      }
      ctx.interpolationQuality = .high
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: px, height: px))
      guard let decoded = ctx.makeImage() else { return NSImage(size: targetSize) }
      let image = NSImage(cgImage: decoded, size: targetSize)
      songbirdCache[key] = image
      return image
    }

    static func clearImageCache() {
      songbirdCache.removeAll(keepingCapacity: false)
    }

    private static func drawIcon(
      size: CGFloat, template: Bool = true, _ body: (CGContext, CGFloat) -> Void
    ) -> NSImage {
      let px = Int((size * 2).rounded())
      guard
        let ctx = CGContext(
          data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
          space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else {
        return NSImage(size: NSSize(width: size, height: size))
      }
      ctx.scaleBy(x: 2, y: 2)
      ctx.setAllowsAntialiasing(true)
      ctx.setShouldAntialias(true)
      body(ctx, size)
      guard let cg = ctx.makeImage() else { return NSImage(size: NSSize(width: size, height: size)) }
      let image = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
      image.isTemplate = template
      return image
    }

    enum StatusIconKind { case mic, waveform, active }
    private static var statusIcons: [StatusIconKind: NSImage] = [:]

    static func statusIcon(_ kind: StatusIconKind) -> NSImage {
      if let cached = statusIcons[kind] { return cached }
      let img = drawIcon(size: 18, template: true) { ctx, s in
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch kind {
        case .mic:
          let capsule = CGRect(x: 6.5, y: 6.5, width: 5, height: 8.5)
          ctx.addPath(CGPath(roundedRect: capsule, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
          ctx.fillPath()
          ctx.setLineWidth(1.5)
          ctx.addArc(center: CGPoint(x: s / 2, y: 8.8), radius: 4.5, startAngle: .pi, endAngle: 0, clockwise: false)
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
            let rect = CGRect(x: startX + CGFloat(idx) * spacing, y: (s - h) / 2, width: barW, height: h)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
            ctx.fillPath()
          }
        case .active:
          ctx.setLineWidth(1.6)
          ctx.strokeEllipse(in: CGRect(x: 2.2, y: 2.2, width: 13.6, height: 13.6))
          ctx.fillEllipse(in: CGRect(x: 5.5, y: 5.5, width: 7, height: 7))
        }
      }
      statusIcons[kind] = img
      return img
    }

    static func glyphEllipsis(size: CGFloat = 18) -> NSImage {
      drawIcon(size: size, template: true) { ctx, s in
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: CGRect(x: 1.5, y: 1.5, width: s - 3, height: s - 3))
        let r: CGFloat = 1.25
        for dx in [-4.0, 0.0, 4.0] as [CGFloat] {
          ctx.fillEllipse(in: CGRect(x: s / 2 + dx - r, y: s / 2 - r, width: r * 2, height: r * 2))
        }
      }
    }

    static func glyphSliders(size: CGFloat = 18) -> NSImage {
      drawIcon(size: size, template: true) { ctx, s in
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setFillColor(gray: 0, alpha: 1)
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

    static func glyphX(size: CGFloat = 14, color: NSColor? = nil) -> NSImage {
      drawIcon(size: size, template: color == nil) { ctx, s in
        let stroke = (color ?? .black).usingColorSpace(.sRGB) ?? .black
        ctx.setStrokeColor(stroke.cgColor)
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

    static func glyphCircleX(size: CGFloat = 22, color: NSColor = .white) -> NSImage {
      drawIcon(size: size, template: false) { ctx, s in
        let c = color.usingColorSpace(.sRGB) ?? .white
        ctx.setFillColor(c.withAlphaComponent(0.24).cgColor)
        ctx.fillEllipse(in: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        ctx.setStrokeColor(c.cgColor)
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

    static func glyphStopSquare(size: CGFloat = 12, color: NSColor = .white) -> NSImage {
      drawIcon(size: size, template: false) { ctx, s in
        let c = color.usingColorSpace(.sRGB) ?? .white
        ctx.setFillColor(c.cgColor)
        let inset: CGFloat = s * 0.14
        let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
      }
    }

    static func glyphMic(size: CGFloat = 15, color: NSColor = MacTheme.song) -> NSImage {
      drawIcon(size: size, template: false) { ctx, s in
        let c = color.usingColorSpace(.sRGB) ?? .black
        ctx.setFillColor(c.cgColor)
        ctx.setStrokeColor(c.cgColor)
        ctx.setLineCap(.round)
        let capsule = CGRect(x: s * 0.34, y: s * 0.36, width: s * 0.32, height: s * 0.52)
        ctx.addPath(
          CGPath(roundedRect: capsule, cornerWidth: capsule.width / 2, cornerHeight: capsule.width / 2, transform: nil))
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

    static func glyphKey(size: CGFloat = 15, color: NSColor = MacTheme.song) -> NSImage {
      drawIcon(size: size, template: false) { ctx, s in
        let c = color.usingColorSpace(.sRGB) ?? .black
        ctx.setStrokeColor(c.cgColor)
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

    static func glyphGear(size: CGFloat = 15, color: NSColor = MacTheme.song) -> NSImage {
      drawIcon(size: size, template: false) { ctx, s in
        let c = color.usingColorSpace(.sRGB) ?? .black
        ctx.setStrokeColor(c.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: s * 0.22, y: s * 0.22, width: s * 0.56, height: s * 0.56))
        ctx.strokeEllipse(in: CGRect(x: s * 0.38, y: s * 0.38, width: s * 0.24, height: s * 0.24))
      }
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
      ctx.setFillColor(gray: 1, alpha: 1)
      WaveformRenderer.draw(history, in: ctx, size: bounds.size)
    }
  }

  /// Blue vertical/diagonal gradient card backed by CAGradientLayer.
  final class MacGradientView: NSView {
    private let gradient = CAGradientLayer()
    private let cornerRadius: CGFloat
    private let colors: [NSColor]

    init(cornerRadius: CGFloat, colors: [NSColor] = [MacTheme.song, MacTheme.songDeep]) {
      self.cornerRadius = cornerRadius
      self.colors = colors
      super.init(frame: .zero)
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      gradient.startPoint = CGPoint(x: 0, y: 1)
      gradient.endPoint = CGPoint(x: 1, y: 0)
      gradient.cornerRadius = cornerRadius
      gradient.masksToBounds = true
      gradient.colors = colors.map { ($0.usingColorSpace(.sRGB) ?? $0).cgColor }
      layer?.addSublayer(gradient)
      layer?.cornerRadius = cornerRadius
      layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      gradient.frame = bounds
      CATransaction.commit()
    }
  }

  /// Rounded card view that tracks Light / Dark appearance changes cleanly.
  final class MacCardView: NSView {
    private let fillColor: NSColor
    private let borderColor: NSColor?
    private let cornerRadius: CGFloat

    init(fillColor: NSColor, cornerRadius: CGFloat, borderColor: NSColor? = nil) {
      self.fillColor = fillColor
      self.cornerRadius = cornerRadius
      self.borderColor = borderColor
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = cornerRadius
      layer?.masksToBounds = true
      updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors()
    }

    private func updateColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = fillColor.cgColor
        if let borderColor {
          layer?.borderColor = borderColor.cgColor
          layer?.borderWidth = 1
        }
      }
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

  /// Helper factory for crisp, non-editable AppKit labels.
  @MainActor
  func makeMacLabel(
    _ text: String = "",
    font: NSFont = .systemFont(ofSize: 13),
    color: NSColor = .labelColor,
    wrapping: Bool = false
  ) -> NSTextField {
    let field = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    field.isEditable = false
    field.isSelectable = false
    field.drawsBackground = false
    field.isBezeled = false
    field.translatesAutoresizingMaskIntoConstraints = false
    if wrapping {
      field.lineBreakMode = .byWordWrapping
      field.maximumNumberOfLines = 0
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    return field
  }
#endif
