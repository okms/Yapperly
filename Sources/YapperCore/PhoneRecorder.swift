import Foundation

/// What the iPhone and iPad recorder shows for a take: one large primary control, with Cancel
/// and an optional translated finish beside it while recording. Shared by both layouts so the
/// compact and regular widths cannot drift apart.
public struct PhoneRecorderControls: Sendable, Equatable {
  public enum Primary: Sendable, Equatable {
    case record, stop, working, setup, settings, restricted
  }

  public let primary: Primary
  /// The primary control's label, also read by VoiceOver.
  public let title: String
  /// One or two words beside the elapsed time.
  public let status: String
  public let showsCancel: Bool
  /// Present while recording when the take can finish in another language. Kept on screen
  /// rather than in a menu, like the Mac capsule, so translation stays one tap away.
  public let translateTitle: String?
  public let isActive: Bool

  public var primaryEnabled: Bool { primary != .working && primary != .restricted }

  public init(
    phase: Flow.Phase, next: Consent.Action, canCancel: Bool, translation: TranslationTarget?
  ) {
    isActive = phase != .idle
    showsCancel = phase != .idle && canCancel
    translateTitle = phase == .recording ? translation.map { "Finish in " + $0.name } : nil
    switch phase {
    case .idle:
      switch next {
      case .provider: (primary, title, status) = (.setup, "Set up dictation", "Setup needed")
      case .request: (primary, title, status) = (.record, "Start dictation", "First dictation")
      case .settings:
        (primary, title, status) = (.settings, "Open microphone settings", "Microphone off")
      case .restricted:
        (primary, title, status) = (.restricted, "Microphone restricted", "Access restricted")
      case .record: (primary, title, status) = (.record, "Start dictation", "Ready")
      }
    case .recording: (primary, title, status) = (.stop, "Finish", "Listening")
    case .preparing: (primary, title, status) = (.working, "Connecting…", "Connecting…")
    case .finishing: (primary, title, status) = (.working, "Finishing…", "Finishing…")
    case .translating: (primary, title, status) = (.working, "Translating…", "Translating…")
    case .delivering: (primary, title, status) = (.working, "Inserting…", "Inserting…")
    }
  }

  /// Elapsed recording time as minutes and seconds, such as 1:23.
  public static func clock(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return "\(s / 60):" + (s % 60 < 10 ? "0" : "") + "\(s % 60)"
  }
}

/// How many speech bars fit a meter. The same pitch keeps bars equally fine on an iPhone,
/// an iPad and the keyboard, while the cap bounds drawing work on wide windows.
public enum SpeechBarDensity {
  public static let minimum = 12
  public static let maximum = 96

  public static func count(width: Double, pitch: Double = 4) -> Int {
    guard width.isFinite, width > 0, pitch.isFinite, pitch > 0 else { return minimum }
    let ratio = width / pitch
    guard ratio.isFinite else { return maximum }
    return Int(min(Double(maximum), max(Double(minimum), ratio)))
  }
}
