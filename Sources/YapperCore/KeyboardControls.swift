import Foundation

/// Compact provider and mode description for the keyboard's active-route badge.
public struct KeyboardBadge: Sendable, Equatable {
  public enum ProviderIcon: String, Sendable, Equatable, CaseIterable {
    case gemini, openAI, grok, deepgram, custom, onDevice
  }
  public enum Mode: String, Sendable, Equatable, CaseIterable {
    case live, batch, onDevice
  }

  public let providerIcon: ProviderIcon
  public let mode: Mode
  public let providerName: String
  public let modeName: String
  public let compactLabel: String
  public let pickerTitle: String
  public let accessibilityLabel: String

  public init(choice: KeyboardChoice) {
    self.init(route: choice.route, model: choice.model)
  }

  public init(route: Route, model: String) {
    let icon: ProviderIcon
    let name: String
    switch route {
    case .live, .batch: (icon, name) = (.gemini, "Google")
    case .openAILive, .openAIBatch: (icon, name) = (.openAI, "OpenAI")
    case .xaiLive, .xaiBatch: (icon, name) = (.grok, "Grok")
    case .deepgramLive, .deepgramBatch: (icon, name) = (.deepgram, "Deepgram")
    case .compatible: (icon, name) = (.custom, "Custom")
    case .apple: (icon, name) = (.onDevice, "On-device")
    }
    providerIcon = icon
    providerName = name
    if route == .apple {
      mode = .onDevice
      modeName = "On-device"
      compactLabel = "On-device"
      pickerTitle = "On-device"
      accessibilityLabel = "On-device"
      return
    }
    mode = route.isLive ? .live : .batch
    modeName = route.isLive ? "Live" : "Batch"
    compactLabel = model
    pickerTitle = "\(name) · \(modeName)"
    accessibilityLabel = "\(name), \(modeName), \(model)"
  }
}

public enum SpacebarHoldMode: String, Codable, Sendable, Equatable, CaseIterable {
  case cursorTrackpad
  case holdToDictate
}

/// Space-bar trackpad: a hold or a drag turns the key into a cursor mover.
public struct KeyboardTrackpad: Sendable, Equatable {
  public enum Outcome: Sendable, Equatable { case insertSpace, none }
  public struct Step: Sendable, Equatable {
    public let activated: Bool
    public let characterOffset: Int
    public init(activated: Bool, characterOffset: Int) {
      self.activated = activated
      self.characterOffset = characterOffset
    }
  }

  public static let holdActivationDelay: Duration = .milliseconds(300)

  public private(set) var isActive = false
  public let pointsPerCharacter: Double
  public let activationDragDistance: Double
  public var holdMode: SpacebarHoldMode
  private var isTracking = false
  private var dictatingFromHold = false
  private var originX = 0.0
  private var lastX = 0.0
  private var residual = 0.0

  public var isHoldDictating: Bool { dictatingFromHold }

  public init(
    pointsPerCharacter: Double = 10,
    activationDragDistance: Double = 14,
    holdMode: SpacebarHoldMode = .cursorTrackpad
  ) {
    self.pointsPerCharacter = pointsPerCharacter.isFinite && pointsPerCharacter >= 1 ? pointsPerCharacter : 10
    self.activationDragDistance = activationDragDistance.isFinite && activationDragDistance > 0 ? activationDragDistance : 14
    self.holdMode = holdMode
  }

  public mutating func beginTouch(at x: Double) {
    guard x.isFinite else {
      reset()
      return
    }
    isTracking = true
    isActive = false
    dictatingFromHold = false
    originX = x
    lastX = x
    residual = 0
  }

  public mutating func activateFromHold() -> Bool {
    guard holdMode != .holdToDictate, isTracking, !isActive else { return false }
    isActive = true
    residual = 0
    return true
  }

  public mutating func activateHoldDictation() -> Bool {
    guard holdMode == .holdToDictate, isTracking, !isActive, !dictatingFromHold else { return false }
    dictatingFromHold = true
    return true
  }

  public mutating func move(to x: Double, velocity: Double = 0) -> Step {
    guard isTracking, x.isFinite else { return Step(activated: false, characterOffset: 0) }
    if dictatingFromHold {
      lastX = x
      return Step(activated: false, characterOffset: 0)
    }
    let safeVelocity = velocity.isFinite ? velocity : 0
    let delta = x - lastX
    lastX = x
    guard isActive else {
      guard abs(x - originX) >= activationDragDistance else {
        return Step(activated: false, characterOffset: 0)
      }
      isActive = true
      residual = 0
      return Step(activated: true, characterOffset: 0)
    }
    let speed = abs(safeVelocity)
    let multiplier = speed <= 250 ? 1.0 : min(2.5, 1.0 + (speed - 250) / 500.0)
    // Reverse at once on a deliberate change of direction, but ignore sub-2pt tremor.
    if ((residual > 0 && delta < 0) || (residual < 0 && delta > 0)) && abs(delta) >= 2.0 {
      residual = 0
    }
    residual += delta * multiplier
    let rawChars = (residual / pointsPerCharacter).rounded(.towardZero)
    guard rawChars.isFinite else {
      residual = 0
      return Step(activated: false, characterOffset: 0)
    }
    let chars = Int(min(10_000, max(-10_000, rawChars)))
    if chars != 0 { residual -= Double(chars) * pointsPerCharacter }
    return Step(activated: false, characterOffset: chars)
  }

  public mutating func endTouch(inside: Bool) -> Outcome {
    if dictatingFromHold {
      reset()
      return .none
    }
    let shouldInsert = isTracking && !isActive && inside
    reset()
    return shouldInsert ? .insertSpace : .none
  }

  public mutating func cancel() {
    reset()
  }

  private mutating func reset() {
    isTracking = false
    isActive = false
    dictatingFromHold = false
    originX = 0
    lastX = 0
    residual = 0
  }
}

public struct KeyboardHoldDictation: Sendable, Equatable {
  public static let defaultThreshold: Duration = .milliseconds(400)

  public enum Phase: Sendable, Equatable { case idle, pressing, held }
  public enum ReleaseAction: Sendable, Equatable { case none, tap, finishHold }

  public private(set) var phase = Phase.idle
  public let threshold: Duration
  private var pressedAt: ContinuousClock.Instant?

  public init(threshold: Duration = KeyboardHoldDictation.defaultThreshold) {
    self.threshold = threshold
  }

  public mutating func pressDown(at now: ContinuousClock.Instant = .now) {
    phase = .pressing
    pressedAt = now
  }

  public mutating func holdTimerFired(at now: ContinuousClock.Instant = .now) -> Bool {
    guard phase == .pressing else { return false }
    phase = .held
    return true
  }

  public mutating func release(inside: Bool, at now: ContinuousClock.Instant = .now) -> ReleaseAction {
    let action: ReleaseAction
    if phase == .held {
      action = .finishHold
    } else if phase == .pressing {
      if let pressedAt, now - pressedAt >= threshold {
        action = .finishHold
      } else {
        action = inside ? .tap : .none
      }
    } else {
      action = .none
    }
    reset()
    return action
  }

  public mutating func cancel() {
    reset()
  }

  private mutating func reset() {
    phase = .idle
    pressedAt = nil
  }
}

/// Auto-repeat timing for held keys such as backspace.
public enum KeyboardRepeatSchedule: Sendable {
  public static let initialDelay: Duration = .milliseconds(350)
  public static let normalInterval: Duration = .milliseconds(90)
  public static let fastInterval: Duration = .milliseconds(45)
  public static let accelerationThreshold = 10

  public static func interval(forRepeat count: Int) -> Duration {
    count >= accelerationThreshold ? fastInterval : normalInterval
  }
}

public enum KeyboardKeyAction: Sendable, Equatable, CaseIterable {
  case comma, period, space, backspace, returnKey

  public var insertedText: String? {
    switch self {
    case .comma: ","
    case .period: "."
    case .space: " "
    case .backspace: nil
    case .returnKey: "\n"
    }
  }
}

/// Return-key appearance for the host field's return key type.
public struct KeyboardReturnStyle: Sendable, Equatable {
  /// Raw values match `UIReturnKeyType`.
  public enum Kind: Int, Sendable, Equatable, CaseIterable {
    case standard = 0, go, google, join, next, route, search, send, yahoo, done, emergencyCall,
      continueAction
  }

  public let symbolName: String
  public let accessibilityLabel: String
  public let isProminent: Bool

  public init(kind: Kind) {
    switch kind {
    case .send: (symbolName, accessibilityLabel, isProminent) = ("paperplane.fill", "Send", true)
    case .search, .google, .yahoo:
      (symbolName, accessibilityLabel, isProminent) = ("magnifyingglass", "Search", true)
    case .go: (symbolName, accessibilityLabel, isProminent) = ("arrow.right", "Go", true)
    case .next: (symbolName, accessibilityLabel, isProminent) = ("arrow.right", "Next", false)
    case .done: (symbolName, accessibilityLabel, isProminent) = ("checkmark", "Done", true)
    case .join: (symbolName, accessibilityLabel, isProminent) = ("return", "Join", true)
    case .route: (symbolName, accessibilityLabel, isProminent) = ("return", "Route", true)
    case .continueAction:
      (symbolName, accessibilityLabel, isProminent) = ("return", "Continue", false)
    case .emergencyCall:
      (symbolName, accessibilityLabel, isProminent) = ("return", "Emergency Call", false)
    case .standard: (symbolName, accessibilityLabel, isProminent) = ("return", "Return", false)
    }
  }

  public init(rawReturnKeyType: Int) {
    self.init(kind: Kind(rawValue: rawReturnKeyType) ?? .standard)
  }
}
