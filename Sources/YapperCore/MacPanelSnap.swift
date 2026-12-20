import Foundation

public enum MacSnapAnchor: String, Codable, CaseIterable, Sendable {
  case bottomCenter, bottomLeft, bottomRight, topCenter, topLeft, topRight

  public var expandsUpward: Bool {
    switch self {
    case .bottomCenter, .bottomLeft, .bottomRight: true
    case .topCenter, .topLeft, .topRight: false
    }
  }

  public var label: String {
    switch self {
    case .bottomCenter: "Bottom Center"
    case .bottomLeft: "Bottom Left"
    case .bottomRight: "Bottom Right"
    case .topCenter: "Top Center"
    case .topLeft: "Top Left"
    case .topRight: "Top Right"
    }
  }
}

public struct MacSnapTarget: Sendable, Equatable {
  public let anchor: MacSnapAnchor
  public let frame: MacRect
  public init(anchor: MacSnapAnchor, frame: MacRect) {
    self.anchor = anchor
    self.frame = frame
  }
  public var expandsUpward: Bool { anchor.expandsUpward }
}

public enum MacPanelSnap: Sendable {
  public static let magnetBreakDistance: Double = 28
  public static let storageKeyPrefix = "macPanelSnapAnchor."

  public static func targets(width: Double, height: Double, metrics: MacScreenMetrics, margin: Double = 18) -> [MacSnapTarget] {
    MacSnapAnchor.allCases.map { anchor in
      MacSnapTarget(anchor: anchor, frame: anchoredFrame(for: anchor, width: width, height: height, metrics: metrics, margin: margin))
    }
  }

  public static func anchoredFrame(
    for anchor: MacSnapAnchor, width: Double, height: Double, metrics: MacScreenMetrics,
    margin: Double = 18
  ) -> MacRect {
    let visible = metrics.visibleFrame
    let safeMargin = margin.isFinite && margin > 0 ? margin : 0
    let availW = max(0, visible.width - 2 * safeMargin)
    let availH = max(0, visible.height - 2 * safeMargin)
    let finalW = width.isFinite && width > 0 ? min(width, availW > 0 ? availW : visible.width) : 0
    let finalH = height.isFinite && height > 0 ? min(height, availH > 0 ? availH : visible.height) : 0
    let x: Double
    let y: Double
    switch anchor {
    case .bottomCenter, .topCenter:
      x = visible.midX - finalW / 2
    case .bottomLeft, .topLeft:
      x = visible.minX + safeMargin
    case .bottomRight, .topRight:
      x = visible.maxX - safeMargin - finalW
    }
    switch anchor {
    case .bottomCenter, .bottomLeft, .bottomRight:
      y = visible.minY + safeMargin
    case .topCenter, .topLeft, .topRight:
      y = visible.maxY - safeMargin - finalH
    }
    return MacRect(x: x, y: y, width: finalW, height: finalH)
  }

  public static func nearestTarget(for frame: MacRect, in targets: [MacSnapTarget]) -> MacSnapTarget? {
    guard !targets.isEmpty else { return nil }
    var best: MacSnapTarget? = nil
    var bestDist = Double.greatestFiniteMagnitude
    for t in targets {
      let dx = frame.midX - t.frame.midX
      let dy = frame.midY - t.frame.midY
      let d = hypot(dx, dy)
      if d < bestDist { bestDist = d; best = t }
    }
    return best
  }

  public static func shouldBreakFree(dx: Double, dy: Double) -> Bool {
    guard dx.isFinite, dy.isFinite else { return false }
    return hypot(dx, dy) >= magnetBreakDistance
  }

  public static func resizedSnappedFrame(current: MacRect, newHeight: Double, anchor: MacSnapAnchor, metrics: MacScreenMetrics, margin: Double = 12) -> MacRect {
    guard newHeight.isFinite, newHeight > 0 else { return current }
    let visible = metrics.visibleFrame
    let y: Double
    if anchor.expandsUpward {
      if current.minY + newHeight > visible.maxY - margin {
        y = max(visible.minY, visible.maxY - margin - newHeight)
      } else {
        y = current.minY
      }
    } else {
      y = max(visible.minY + margin, current.maxY - newHeight)
    }
    return MacRect(x: current.x, y: y, width: current.width, height: newHeight)
  }
}

public struct MacSpring2D: Sendable, Equatable {
  public var x: Double
  public var y: Double
  public var vx: Double
  public var vy: Double
  public init(x: Double, y: Double, vx: Double = 0, vy: Double = 0) {
    self.x = x; self.y = y; self.vx = vx; self.vy = vy
  }
  public mutating func step(toward targetX: Double, targetY: Double, dt: Double, stiffness: Double = 380, damping: Double = 36) {
    guard dt.isFinite, targetX.isFinite, targetY.isFinite else { return }
    let clampedDt = min(max(dt, 0), 0.05)
    guard clampedDt > 0 else { return }
    // Semi-implicit Euler: update velocity then position
    let ax = -stiffness * (x - targetX) - damping * vx
    let ay = -stiffness * (y - targetY) - damping * vy
    vx += ax * clampedDt
    vy += ay * clampedDt
    x += vx * clampedDt
    y += vy * clampedDt
  }
  public func isSettled(targetX: Double, targetY: Double, epsilon: Double = 0.35) -> Bool {
    let dist = hypot(x - targetX, y - targetY)
    let speed = hypot(vx, vy)
    return dist < epsilon && speed < epsilon * 2
  }
}
