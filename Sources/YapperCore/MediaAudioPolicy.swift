import Foundation

/// Whether Yapperly may lower other apps' media playback while dictating.
public enum MediaDuckingMode: String, CaseIterable, Codable, Sendable {
  case off = "Off"
  case lowerVolume = "Lower volume"
}

/// Pure math for lowering system media volume during dictation and restoring it afterwards.
public enum MediaDuckingCalculator: Sendable {
  /// The volume to duck to, or `nil` when nothing should change (mode off, invalid input, or
  /// the current volume is already at or below the floor).
  public static func targetVolume(
    current: Float,
    mode: MediaDuckingMode,
    factor: Float = 0.25,
    floor: Float = 0.05
  ) -> Float? {
    guard mode != .off, current.isFinite, current > floor else { return nil }
    let clamped = min(max(current, 0), 1)
    let ducked = max(floor, clamped * min(max(factor, 0.05), 0.9))
    return ducked < clamped ? ducked : nil
  }

  /// True when system volume still matches what we ducked it to, so restoring is safe.
  /// If the user adjusted volume mid-dictation, we must not clobber their new choice.
  public static func shouldRestore(
    current: Float,
    expectedDucked: Float,
    tolerance: Float = 0.04
  ) -> Bool {
    current.isFinite && expectedDucked.isFinite && abs(current - expectedDucked) <= tolerance
  }
}

/// Gentle advisories shown before or during dictation.
public enum ClamshellPolicy: Sendable {
  /// Warning for the muffled built-in microphone when the lid is closed, unless a meeting
  /// audio setup is already steering the user elsewhere.
  public static func warning(lidClosed: Bool, isBuiltInMic: Bool, isMeeting: Bool = false) -> String? {
    guard lidClosed && isBuiltInMic && !isMeeting else { return nil }
    return "MacBook lid is closed — built-in microphone may sound muffled. Select an external microphone."
  }
}

/// Downsamples 16-bit signed little-endian mono PCM into normalized bar peaks for waveform views.
public enum WaveformEnvelope: Sendable {
  /// `count` bar peaks in `0...1`, one per equal bucket of samples; quiet recordings keep their
  /// true small peaks, loud ones are scaled softly against the loudest peak (at least 0.15).
  public static func peaks(from pcm: Data, count: Int) -> [Float] {
    guard count > 0 else { return [] }
    let sampleCount = pcm.count / 2
    guard sampleCount > 0 else { return [Float](repeating: 0, count: count) }
    var samples = [Int16](repeating: 0, count: sampleCount)
    pcm.withUnsafeBytes { raw in
      for index in 0..<sampleCount {
        let low = UInt16(raw[index * 2])
        let high = UInt16(raw[index * 2 + 1]) << 8
        samples[index] = Int16(bitPattern: low | high)
      }
    }
    var peaks = [Float](repeating: 0, count: count)
    var maxPeak: Float = 0
    for bucket in 0..<count {
      let start = (sampleCount * bucket) / count
      let end = (sampleCount * (bucket + 1)) / count
      var peak: Float = 0
      for index in start..<end {
        let magnitude = Float(abs(Int32(samples[index]))) / 32768.0
        if magnitude > peak { peak = magnitude }
      }
      peaks[bucket] = peak
      if peak > maxPeak { maxPeak = peak }
    }
    guard maxPeak > 0.05 else { return peaks }
    let reference = max(maxPeak, 0.15)
    for index in peaks.indices {
      peaks[index] = min(max(peaks[index] / reference, 0), 1)
    }
    return peaks
  }
}

/// Local, user-initiated exports of the take history. Nothing leaves the device unless the
/// user shares the produced file.
public enum HistoryExport: Sendable {
  /// A clean Markdown document: title, stats summary, then one section per take.
  public static func markdown(_ takes: [Take], now: Date = Date(), calendar: Calendar = .current) -> String {
    var lines = ["# Yapperly History", ""]
    lines.append(DictationStats.compute(from: takes, now: now, calendar: calendar).summaryLine)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    for take in takes {
      lines.append("")
      lines.append("## \(formatter.string(from: take.date))")
      var metadata = ["\(take.wordCount) words"]
      if let seconds = take.durationSeconds, seconds > 0 { metadata.append("\(seconds)s") }
      if let route = take.routeName, !route.isEmpty { metadata.append(route) }
      if let model = take.modelName, !model.isEmpty { metadata.append(model) }
      if let preset = take.presetName, !preset.isEmpty { metadata.append(preset) }
      lines.append(metadata.joined(separator: " · "))
      lines.append("")
      lines.append(take.text)
    }
    return lines.joined(separator: "\n")
  }

  /// One compact JSON object per line with sorted keys and ISO-8601 dates, for deterministic diffs.
  public static func jsonl(_ takes: [Take]) throws -> String {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return try takes.map { take in
      String(decoding: try encoder.encode(take), as: UTF8.self)
    }.joined(separator: "\n")
  }
}
