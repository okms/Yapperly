import Foundation

/// Privacy-safe, numeric-only timings for a single dictation take.
/// Contains no transcript text, audio, secrets, or app names.
public struct DictationTimings: Sendable, Equatable {
  public let startToMic: Duration?
  public let micToFirstFrame: Duration?
  /// Tap to the first captured audio frame, also where no microphone-start mark exists.
  public let startToFirstFrame: Duration?
  public let liveHandshake: Duration?
  /// Tap to the first words from the provider: a Live partial, or the first batch result.
  public let startToFirstText: Duration?
  public let stopToEncode: Duration?
  public let stopToTranscript: Duration?
  public let postProcess: Duration?
  public let delivery: Duration?
  public let stopToDelivered: Duration?
  public let total: Duration?
  public let route: Route

  public init(
    route: Route,
    startToMic: Duration? = nil,
    micToFirstFrame: Duration? = nil,
    startToFirstFrame: Duration? = nil,
    liveHandshake: Duration? = nil,
    startToFirstText: Duration? = nil,
    stopToEncode: Duration? = nil,
    stopToTranscript: Duration? = nil,
    postProcess: Duration? = nil,
    delivery: Duration? = nil,
    stopToDelivered: Duration? = nil,
    total: Duration? = nil
  ) {
    self.route = route
    self.startToMic = startToMic
    self.micToFirstFrame = micToFirstFrame
    self.startToFirstFrame = startToFirstFrame
    self.liveHandshake = liveHandshake
    self.startToFirstText = startToFirstText
    self.stopToEncode = stopToEncode
    self.stopToTranscript = stopToTranscript
    self.postProcess = postProcess
    self.delivery = delivery
    self.stopToDelivered = stopToDelivered
    self.total = total
  }

  /// Compact single-line summary containing only the route and
  /// non-nil integer millisecond durations. No user content.
  public var summary: String {
    var parts: [String] = ["route=\(route.rawValue)"]
    func add(_ label: String, _ duration: Duration?) {
      if let duration { parts.append("\(label)=\(Self.milliseconds(duration))ms") }
    }
    add("start", startToMic)
    add("first", micToFirstFrame)
    add("frame", startToFirstFrame)
    add("ws", liveHandshake)
    add("text", startToFirstText)
    add("encode", stopToEncode)
    add("stop2tx", stopToTranscript)
    add("post", postProcess)
    add("deliver", delivery)
    add("stop2deliver", stopToDelivered)
    add("total", total)
    return parts.joined(separator: " ")
  }

  /// Non-negative, rounded milliseconds for a duration.
  public static func milliseconds(_ duration: Duration) -> Int {
    if duration < .zero { return 0 }
    let components = duration.components
    let value = Double(components.seconds) * 1000
      + Double(components.attoseconds) / 1_000_000_000_000_000
    return Int(value.rounded(.toNearestOrAwayFromZero))
  }
}

/// Records monotonic stage instants for a dictation take and derives
/// `DictationTimings` from them. Holds no user content.
public struct DictationWaterfall: Sendable {
  public enum Stage: String, Sendable, CaseIterable {
    case trigger, accessChecked, micStarted, firstFrame, liveConnecting, liveReady,
      firstText, stopped, encoded, transcriptionDone, postProcessDone, delivered
  }

  public let route: Route
  private var marks: [Stage: ContinuousClock.Instant] = [:]

  public init(route: Route, start: ContinuousClock.Instant = .now) {
    self.route = route
    marks[.trigger] = start
  }

  /// Records (or overwrites) a stage instant.
  public mutating func mark(_ stage: Stage, at instant: ContinuousClock.Instant = .now) {
    marks[stage] = instant
  }

  /// Records a stage only if not already recorded; the earliest mark wins.
  public mutating func markOnce(_ stage: Stage, at instant: ContinuousClock.Instant = .now) {
    guard marks[stage] == nil else { return }
    marks[stage] = instant
  }

  public func instant(for stage: Stage) -> ContinuousClock.Instant? {
    marks[stage]
  }

  public func timings() -> DictationTimings {
    func interval(_ from: Stage, _ to: Stage) -> Duration? {
      guard let start = marks[from], let end = marks[to] else { return nil }
      let duration = end - start
      return duration < .zero ? nil : duration
    }
    // Delivery base: postProcessDone, falling back to transcriptionDone.
    let deliveryBase: Stage? = marks[.postProcessDone] != nil ? .postProcessDone
      : (marks[.transcriptionDone] != nil ? .transcriptionDone : nil)
    let delivery: Duration? = {
      guard let base = deliveryBase, let delivered = marks[.delivered] else { return nil }
      let duration = delivered - marks[base]!
      return duration < .zero ? nil : duration
    }()
    // Total end: delivered, else postProcessDone, else transcriptionDone.
    let totalEnd: Stage? = marks[.delivered] != nil ? .delivered
      : (marks[.postProcessDone] != nil ? .postProcessDone
        : (marks[.transcriptionDone] != nil ? .transcriptionDone : nil))
    let total: Duration? = {
      guard let endStage = totalEnd, let start = marks[.trigger] else { return nil }
      let duration = marks[endStage]! - start
      return duration < .zero ? nil : duration
    }()

    return DictationTimings(
      route: route,
      startToMic: interval(.trigger, .micStarted),
      micToFirstFrame: interval(.micStarted, .firstFrame),
      startToFirstFrame: interval(.trigger, .firstFrame),
      liveHandshake: interval(.liveConnecting, .liveReady),
      startToFirstText: interval(.trigger, .firstText),
      stopToEncode: interval(.stopped, .encoded),
      stopToTranscript: interval(.stopped, .transcriptionDone),
      postProcess: interval(.transcriptionDone, .postProcessDone),
      delivery: delivery,
      stopToDelivered: interval(.stopped, .delivered),
      total: total
    )
  }
}

#if canImport(Darwin)
  import Darwin
#endif

/// How long ago the kernel started this process, for launch timing logs. Numbers only.
public enum ProcessLaunch {
  /// Wall-clock time from process start to `now`. Nil where the start time is unavailable, or
  /// when `now` lies before it.
  public static func elapsed(now: Date = Date()) -> Duration? {
    guard let start = startDate else { return nil }
    let seconds = now.timeIntervalSince(start)
    guard seconds > 0 else { return nil }
    return .milliseconds(Int64((seconds * 1000).rounded()))
  }

  /// Read once: the kernel's record of when this process started.
  public static let startDate: Date? = {
    #if canImport(Darwin)
      var info = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.stride
      var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
      guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else {
        return nil
      }
      let started = info.kp_proc.p_un.__p_starttime
      return Date(
        timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000)
    #else
      return nil
    #endif
  }()
}
