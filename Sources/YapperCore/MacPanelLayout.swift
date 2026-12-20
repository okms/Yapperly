import Foundation

/// Where the Mac dictation panel sits. Keep legacy raw values for saved preferences.
public enum MacPanelStyle: String, Codable, CaseIterable, Sendable {
  case bottomPanel = "Bottom panel"
  case bottomCapsule = "Bottom capsule"
  case notch = "Notch"
  case topCenter = "Top center"
  case none = "None"

  public static let storageKey = "macPanelStyle"
  public static let alwaysShowMiniKey = "macAlwaysShowMiniCapsule"
  public static let clickMenuBarToRecordKey = "macClickMenuBarToRecord"
  public static let defaultStyle: Self = .bottomCapsule

  public init(storedRawValue: String?) {
    self = Self(rawValue: storedRawValue ?? "") ?? .defaultStyle
  }

  public var displayName: String {
    switch self {
    case .bottomPanel: "Classic"
    case .bottomCapsule: "Mini"
    default: rawValue
    }
  }

  public var anchorsAtTop: Bool { self == .bottomCapsule || self == .notch || self == .topCenter }
  public var isCompact: Bool { self == .bottomCapsule }

  public func showsRecordingControls(hovered: Bool, confirmingCancel: Bool, offersTranslation: Bool) -> Bool {
    !confirmingCancel && (!isCompact || hovered || offersTranslation)
  }

  public var isHidden: Bool { self == .none }

  public static let capsuleWaveformHeight: Double = 28

  /// Lift quiet bars in the capsule while easing into full height at the loudest peaks.
  public func waveformLevel(_ level: Float) -> Float {
    guard self == .bottomCapsule, level > 0, level < 1 else { return level }
    return 1.8 * level / (1 + 2.24 * level * level).squareRoot()
  }

  public var summary: String {
    switch self {
    case .bottomPanel: "Centered recorder with a waveform or inline live text."
    case .bottomCapsule: "Compact recorder below the menu bar. Hover for controls."
    case .notch: "Expands from the MacBook notch, or top center on external displays."
    case .topCenter: "Floating glass panel centered below the menu bar."
    case .none: "Menu bar indicator only; no floating dictation panel."
    }
  }
}

/// A Foundation-only rectangle in AppKit screen coordinates (origin at the bottom left).
public struct MacRect: Sendable, Equatable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var minX: Double { x }
  public var midX: Double { x + width / 2 }
  public var maxX: Double { x + width }
  public var minY: Double { y }
  public var midY: Double { y + height / 2 }
  public var maxY: Double { y + height }
}

/// The parts of an `NSScreen` the layout needs, so the geometry stays testable without AppKit.
public struct MacScreenMetrics: Sendable, Equatable {
  public let screenFrame: MacRect
  public let visibleFrame: MacRect
  public let safeTopInset: Double
  public let notchWidth: Double

  public var hasHardwareNotch: Bool { safeTopInset > 0 && notchWidth > 0 }

  public init(
    screenFrame: MacRect, visibleFrame: MacRect, safeTopInset: Double = 0, notchWidth: Double = 0
  ) {
    self.screenFrame = screenFrame
    self.visibleFrame = visibleFrame
    self.safeTopInset = Self.sanitized(safeTopInset)
    self.notchWidth = Self.sanitized(notchWidth)
  }

  /// Width of the camera housing: the gap between the auxiliary top areas on either side of it.
  public static func notchWidth(
    screenWidth: Double, auxLeftWidth: Double, auxRightWidth: Double, safeTopInset: Double
  ) -> Double {
    let inputs = [screenWidth, auxLeftWidth, auxRightWidth, safeTopInset]
    guard inputs.allSatisfy(\.isFinite), safeTopInset > 0, auxLeftWidth > 0, auxRightWidth > 0 else {
      return 0
    }
    return max(0, screenWidth - auxLeftWidth - auxRightWidth)
  }

  private static func sanitized(_ value: Double) -> Double {
    value.isFinite && value > 0 ? value : 0
  }
}

public enum MacPanelGeometry: Sendable {
  /// Keep a dragged meeting panel on its display when a wider status replaces it.
  public static func meetingFrame(size: CGSize, corner: CGPoint, visible: CGRect) -> CGRect {
    let bounds = visible.insetBy(dx: 8, dy: 8)
    let width = min(ceil(size.width), bounds.width)
    let height = min(ceil(size.height), bounds.height)
    return CGRect(
      x: max(bounds.minX, min(corner.x, bounds.maxX) - width),
      y: max(bounds.minY, min(corner.y, bounds.maxY) - height),
      width: width, height: height)
  }

  private static let defaultHeight = 56.0
  private static let edgeMargin = 12.0

  /// Narrowest usable wing beside the notch; below this the panel falls back to top center.
  public static let minimumNotchWingWidth: Double = 72
  public static let defaultNotchHorizontalInset: Double = 14

  public static func usesHardwareNotch(style: MacPanelStyle, metrics: MacScreenMetrics) -> Bool {
    guard style == .notch, metrics.hasHardwareNotch else { return false }
    let maxAllowedWidth = metrics.screenFrame.width - 48
    let minRequiredWidth =
      metrics.notchWidth + 2 * (minimumNotchWingWidth + defaultNotchHorizontalInset)
    return maxAllowedWidth >= minRequiredWidth
  }

  public static func panelWidth(for style: MacPanelStyle, metrics: MacScreenMetrics) -> Double {
    if usesHardwareNotch(style: style, metrics: metrics) {
      let desired = max(metrics.notchWidth + 244, 412)
      return min(max(240, metrics.screenFrame.width - 48), desired)
    }
    if style == .bottomCapsule {
      return min(240, max(200, metrics.visibleFrame.width - 32))
    }
    return min(style == .bottomPanel ? 429 : 388, max(260, metrics.visibleFrame.width - 32))
  }

  /// Room on each side of the hardware notch, so neither wing reaches the camera housing.
  public static func wingWidth(
    totalWidth: Double, notchWidth: Double, horizontalInset: Double = defaultNotchHorizontalInset
  ) -> Double {
    max(0, (totalWidth - notchWidth) / 2 - horizontalInset)
  }

  public static func initialFrame(
    style: MacPanelStyle, metrics: MacScreenMetrics, height: Double
  ) -> MacRect {
    let safeHeight = height.isFinite && height > 0 ? height : defaultHeight
    let width = panelWidth(for: style, metrics: metrics)
    let visible = metrics.visibleFrame
    let x: Double
    var y: Double
    if usesHardwareNotch(style: style, metrics: metrics) {
      x = metrics.screenFrame.midX - width / 2
      y = metrics.screenFrame.maxY - safeHeight
    } else if style.anchorsAtTop {
      x = visible.midX - width / 2
      y = visible.maxY - safeHeight - (style.isCompact ? 2 : 10)
    } else {
      x = visible.midX - width / 2
      y = style == .bottomPanel ? visible.midY - safeHeight / 2 : visible.minY + 24
    }
    if style.anchorsAtTop {
      if visible.height >= safeHeight + edgeMargin {
        y = max(y, visible.minY + edgeMargin)
      } else {
        y = max(visible.minY, y)
      }
    } else {
      y = max(visible.minY, min(y, visible.maxY - safeHeight))
    }
    return MacRect(x: x, y: y, width: width, height: safeHeight)
  }

  public static func resizedFrame(
    current: MacRect, newHeight: Double, style: MacPanelStyle, metrics: MacScreenMetrics
  ) -> MacRect {
    guard newHeight.isFinite, newHeight > 0 else { return current }
    let visible = metrics.visibleFrame
    let y: Double
    if style == .bottomPanel {
      y = max(visible.minY, min(visible.maxY - newHeight, visible.midY - newHeight / 2))
    } else if style.anchorsAtTop {
      let top =
        usesHardwareNotch(style: style, metrics: metrics) ? metrics.screenFrame.maxY : current.maxY
      y = max(visible.minY + (style.isCompact ? 0 : edgeMargin), top - newHeight)
    } else if current.y + newHeight > visible.maxY - edgeMargin {
      y = max(visible.minY, visible.maxY - edgeMargin - newHeight)
    } else {
      y = current.y
    }
    return MacRect(x: current.x, y: y, width: current.width, height: newHeight)
  }
}
