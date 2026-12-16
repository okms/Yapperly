import Foundation

public enum MeetingSpeaker: String, Codable, Sendable, CaseIterable {
  /// The microphone track.
  case me = "Me"
  /// The system audio track.
  case them = "Them"

  fileprivate func label(recorder: String) -> String {
    guard self == .me else { return "Others" }
    let name = recorder.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? rawValue : name
  }
}

extension Route {
  /// Meetings are transcribed from finished audio, so a Live route uses its provider's batch route.
  public var recorded: Route {
    switch self {
    case .live: .batch
    case .openAILive: .openAIBatch
    case .xaiLive: .xaiBatch
    case .deepgramLive: .deepgramBatch
    default: self
    }
  }
}

/// One stretch of speech from one track, in 100 ms frames on the shared meeting timeline.
public struct MeetingTurn: Equatable, Sendable {
  public let speaker: MeetingSpeaker
  public let frames: Range<Int>
  public let voice: Int?
  public init(speaker: MeetingSpeaker, frames: Range<Int>, voice: Int? = nil) {
    self.voice = voice
    self.speaker = speaker
    self.frames = frames
  }
  /// Names this turn in the progress kept beside an unfinished meeting's audio.
  public var key: String { "\(speaker.rawValue):\(frames.lowerBound)-\(frames.upperBound)" }
}

public enum MeetingAudio {
  /// 100 ms of mono 16 kHz audio.
  public static let frameSamples = 1_600
  private static let frameBytes = frameSamples * 2

  /// Signed 24-bit PCM can be packed in three bytes or aligned within a four-byte slot.
  /// Read just the three significant bytes, including the last sample of an unaligned buffer.
  public static func rms24(
    _ bytes: UnsafeRawBufferPointer, stride: Int, offset: Int, bigEndian: Bool
  ) -> Double {
    guard (3...4).contains(stride), (0...(stride - 3)).contains(offset) else { return 0 }
    let count = bytes.count / stride
    guard count > 0 else { return 0 }
    var energy = 0.0
    for sample in 0..<count {
      let i = sample * stride + offset
      let low = Int32(bytes[i + (bigEndian ? 2 : 0)])
      let middle = Int32(bytes[i + 1]) << 8
      let high = Int32(Int8(bitPattern: bytes[i + (bigEndian ? 0 : 2)])) << 16
      let value = Double(high | middle | low) / 8_388_608
      energy += value * value
    }
    return (energy / Double(count)).squareRoot()
  }

  /// Signal level per 100 ms of 16-bit PCM, from 0 to 1. A trailing partial frame counts.
  public static func levels(_ pcm: Data) -> [Float] {
    let samples = pcm.count / 2
    guard samples > 0 else { return [] }
    var result = [Float]()
    result.reserveCapacity(samples / frameSamples + 1)
    pcm.withUnsafeBytes { raw in
      var start = 0
      while start < samples {
        let end = min(start + frameSamples, samples)
        var energy = 0.0
        var index = start
        while index < end {
          let value = Double(
            Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
          energy += value * value
          index += 1
        }
        result.append(Float((energy / Double(end - start)).squareRoot() / 32_768))
        start = end
      }
    }
    return result
  }

  /// The PCM bytes covering `frames`, clamped to the recording.
  public static func bytes(for frames: Range<Int>, in count: Int) -> Range<Int> {
    let even = count - count % 2
    let lower = min(max(frames.lowerBound, 0) * frameBytes, even)
    let upper = min(max(frames.upperBound, 0) * frameBytes, even)
    return lower..<max(lower, upper)
  }

  /// PCM bytes of silence that put a later-starting track on the earliest track's timeline.
  public static func leadingSilence(start: Double?, earliest: Double) -> Int {
    guard let start, start > earliest, start - earliest < 600 else { return 0 }
    return Int(((start - earliest) * 16_000).rounded()) * 2
  }
}

public enum MeetingTurns {
  /// Five minutes, the upload size used for other recorded audio.
  public static let longestTurn = 3_000
  private static let padding = 3

  /// Splits two level tracks into speaker turns ordered by start. At most about `limit` turns are
  /// returned, so a long or lively meeting stays within provider request quotas.
  public static func detect(me: [Float], them: [Float], limit: Int = 240) -> [MeetingTurn] {
    let total = max(me.count, them.count)
    guard total > 0 else { return [] }
    let mine = me + [Float](repeating: 0, count: total - me.count)
    let theirs = them + [Float](repeating: 0, count: total - them.count)
    let theirFloor = threshold(theirs)
    let theirActive = theirs.map { $0 > theirFloor }
    let myActive = unexplained(mine, by: theirs, active: theirActive, floor: theirFloor)
    let spoken =
      runs(myActive).map { (MeetingSpeaker.me, $0) }
      + runs(theirActive).map { (MeetingSpeaker.them, $0) }
    let ordered = spoken.sorted {
      ($0.1.lowerBound, $0.0 == .me ? 0 : 1) < ($1.1.lowerBound, $1.0 == .me ? 0 : 1)
    }
    var result = [MeetingTurn]()
    var scale = 1
    while scale <= 1_024 {
      result = group(ordered, gap: 30 * scale, aside: 15 * scale, levels: (mine, theirs))
      if result.count <= max(limit, 2) { break }
      scale *= 2
    }
    return padded(result, total: total)
  }

  /// Quiet rooms use the dictation floor. Steady noise raises it, within reason.
  private static func threshold(_ levels: [Float]) -> Float {
    let sorted = levels.sorted()
    return min(max(0.002, sorted[sorted.count / 10] * 3), 0.02)
  }

  /// Microphone frames that carry more than the others' audio leaking in from the speakers.
  private static func unexplained(
    _ mine: [Float], by theirs: [Float], active: [Bool], floor: Float
  ) -> [Bool] {
    let myFloor = threshold(mine)
    var ratios = [Float]()
    for index in mine.indices where active[index] { ratios.append(mine[index] / theirs[index]) }
    ratios.sort()
    // The lower fifth reflects the frames where I stayed quiet while they spoke.
    let bleed = ratios.count >= 20 ? ratios[ratios.count / 5] : 0
    return mine.indices.map { index in
      guard mine[index] > myFloor else { return false }
      // Speaker sound reaches the microphone slightly late.
      let reference = theirs[max(0, index - 3)...index].max() ?? 0
      return reference <= floor || mine[index] > 2.5 * bleed * reference
    }
  }

  /// Joins speech across pauses within a sentence and drops clicks.
  private static func runs(_ active: [Bool]) -> [Range<Int>] {
    var result = [Range<Int>]()
    var start: Int?
    var last = 0
    var voiced = 0
    func close() {
      if let start, voiced >= 3 { result.append(start..<(last + 1)) }
    }
    for (index, isActive) in active.enumerated() where isActive {
      if start != nil, index - last > 8 {
        close()
        start = nil
      }
      if start == nil {
        start = index
        voiced = 0
      }
      voiced += 1
      last = index
    }
    close()
    return result
  }

  private static func group(
    _ runs: [(MeetingSpeaker, Range<Int>)], gap: Int, aside: Int,
    levels: (me: [Float], them: [Float])
  ) -> [MeetingTurn] {
    var turns = [MeetingTurn]()
    func extend(_ index: Int, to end: Int) {
      turns[index] = MeetingTurn(
        speaker: turns[index].speaker, frames: turns[index].frames.lowerBound..<end)
    }
    func joins(_ index: Int, _ speaker: MeetingSpeaker, _ run: Range<Int>) -> Bool {
      let turn = turns[index]
      return turn.speaker == speaker && run.lowerBound - turn.frames.upperBound <= gap
        && run.upperBound - turn.frames.lowerBound <= longestTurn
    }
    for (speaker, whole) in runs {
      for run in pieces(whole, levels: speaker == .me ? levels.me : levels.them) {
        let last = turns.count - 1
        if last >= 0, joins(last, speaker, run) {
          extend(last, to: max(turns[last].frames.upperBound, run.upperBound))
        } else if last >= 1, turns[last].frames.count < aside, joins(last - 1, speaker, run) {
          // A brief "yes" from the other side does not end my turn.
          extend(last - 1, to: max(turns[last - 1].frames.upperBound, run.upperBound))
        } else {
          turns.append(MeetingTurn(speaker: speaker, frames: run))
        }
      }
    }
    return turns.sorted { $0.frames.lowerBound < $1.frames.lowerBound }
  }

  /// Cuts speech without a pause at the quietest moment in the last five seconds of each upload.
  private static func pieces(_ run: Range<Int>, levels: [Float]) -> [Range<Int>] {
    var result = [Range<Int>]()
    var start = run.lowerBound
    while run.upperBound - start > longestTurn {
      let limit = start + longestTurn
      var cut = limit
      var quietest = Float.infinity
      for index in (limit - 50)...limit where levels[index - 1] < quietest {
        quietest = levels[index - 1]
        cut = index
      }
      result.append(start..<cut)
      start = cut
    }
    result.append(start..<run.upperBound)
    return result
  }

  /// Keeps word edges without sending the same audio twice for one speaker.
  private static func padded(_ turns: [MeetingTurn], total: Int) -> [MeetingTurn] {
    turns.indices.map { index in
      let turn = turns[index]
      let before = turns[..<index].last { $0.speaker == turn.speaker }?.frames.upperBound ?? 0
      let after =
        turns[(index + 1)...].first { $0.speaker == turn.speaker }?.frames.lowerBound ?? total
      let lower = max(turn.frames.lowerBound - padding, min(before, turn.frames.lowerBound), 0)
      let upper = min(turn.frames.upperBound + padding, max(after, turn.frames.upperBound), total)
      return MeetingTurn(speaker: turn.speaker, frames: lower..<upper)
    }
  }
}

/// Only join consecutive turns from the same track. Leave saved turns as boundaries so
/// recordings started on older versions can reuse every completed upload.
public struct MeetingBatch: Sendable {
  public let turn: MeetingTurn
  public let slices: [Range<Int>]

  public static func plan(_ turns: [MeetingTurn], known: [String: String]) -> [MeetingBatch] {
    var batches = [MeetingBatch]()
    for turn in turns {
      if let last = batches.last, last.turn.speaker == turn.speaker, last.turn.voice == turn.voice,
        known[turn.key] == nil, known[last.turn.key] == nil,
        turn.frames.upperBound - last.turn.frames.lowerBound <= MeetingTurns.longestTurn
      {
        let combined = MeetingTurn(speaker: turn.speaker,
          frames: last.turn.frames.lowerBound..<turn.frames.upperBound, voice: turn.voice)
        batches[batches.count - 1] = MeetingBatch(turn: combined, slices: last.slices + [turn.frames])
      } else {
        batches.append(MeetingBatch(turn: turn, slices: [turn.frames]))
      }
    }
    return batches
  }

  public func audio(from track: Data, lead: Int) -> Data {
    var pcm = Data()
    for slice in slices {
      let bytes = MeetingAudio.bytes(
        for: (slice.lowerBound - lead)..<(slice.upperBound - lead), in: track.count)
      guard bytes.count >= MeetingAudio.frameSamples * 2 else { continue }
      pcm.append(PauseFilter.trim(track[bytes]))
    }
    return pcm
  }
}

public enum MeetingTranscriber {
  /// Transcribes turns a few at a time and returns them in order. Every finished turn is reported
  /// with the number done so far, so a failed meeting can resume without paying for it again.
  public static func run(
    _ turns: [MeetingTurn],
    known: [String: String] = [:],
    concurrent: Int = 1,
    attempts: Int = 3,
    pause: @escaping @Sendable (Int) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    },
    finished: @escaping @Sendable (MeetingTurn, String, Int) async -> Void = { _, _, _ in },
    transcribe: @escaping @Sendable (MeetingTurn) async throws -> String
  ) async throws -> [(MeetingTurn, String)] {
    var texts = turns.map { known[$0.key] }
    var done = texts.filter { $0 != nil }.count
    var waiting = turns.indices.filter { texts[$0] == nil }.makeIterator()
    try await withThrowingTaskGroup(of: (Int, String, Bool).self) { group in
      var paced = false
      func add() {
        guard let index = waiting.next() else { return }
        let turn = turns[index]
        let slowStart = paced
        group.addTask {
          if slowStart { try await pause(6) }
          var throttled = false
          var attempt = 1
          while true {
            try Task.checkCancellation()
            do {
              return (index, try await transcribe(turn), throttled)
            } catch is CancellationError {
              throw CancellationError()
            } catch {
              guard attempt < attempts else { throw error }
              switch (error as? Problem)?.reason {
              case .quotaExhausted: throw error
              case .rateLimited(let hint):
                throttled = true
                let seconds = max(10, hint ?? (60 * attempt))
                guard seconds <= 300 else { throw error }
                try await pause(seconds)
              default:
                try await pause(2 * attempt * attempt)
              }
              attempt += 1
            }
          }
        }
      }
      for _ in 0..<max(1, concurrent) { add() }
      while let (index, text, throttled) = try await group.next() {
        paced = paced || throttled
        texts[index] = text
        done += 1
        await finished(turns[index], text, done)
        add()
      }
    }
    return turns.indices.map { (turns[$0], texts[$0] ?? "") }
  }
}

public struct MeetingLine: Equatable, Sendable {
  public let speaker: MeetingSpeaker
  public let seconds: Int
  public let text: String
  public let voice: Int?
  public init(speaker: MeetingSpeaker, seconds: Int, text: String, voice: Int? = nil) {
    self.voice = voice
    self.speaker = speaker
    self.seconds = seconds
    self.text = text
  }

  /// A remote track may contain multiple people. Never carry a name into another passage.
  func label(recorder: String) -> String {
    if speaker == .them, text.count <= 100,
      let match = text.wholeMatch(
        of: /(?i:(?:(?:hi|hello|hei)[,!.]? )?(?:my name is|jeg heter)) (\p{Lu}[\p{L}’'-]+(?: \p{Lu}[\p{L}’'-]+){0,3})[.!]?/)
    {
      return String(match.1)
    }
    if let voice { return "Speaker \(voice)" }
    return speaker.label(recorder: recorder)
  }
}

public enum MeetingTranscript {
  /// Drops silent turns and joins consecutive turns from one speaker.
  public static func lines(_ parts: [(MeetingTurn, String)]) -> [MeetingLine] {
    var result = [MeetingLine]()
    for (turn, raw) in parts.sorted(by: { $0.0.frames.lowerBound < $1.0.frames.lowerBound }) {
      let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { continue }
      if let last = result.last, last.speaker == turn.speaker, last.voice == turn.voice {
        result[result.count - 1] = MeetingLine(
          speaker: last.speaker, seconds: last.seconds, text: last.text + " " + text, voice: turn.voice)
      } else {
        result.append(
          MeetingLine(speaker: turn.speaker, seconds: turn.frames.lowerBound / 10, text: text, voice: turn.voice))
      }
    }
    return result
  }

  public static func clock(_ seconds: Int) -> String {
    let value = max(0, seconds)
    return value >= 3_600
      ? String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
      : String(format: "%02d:%02d", value / 60, value % 60)
  }

  public static func plain(_ lines: [MeetingLine], recorder: String) -> String {
    lines.map { "\($0.label(recorder: recorder)) · \(clock($0.seconds))\n\($0.text)" }
      .joined(separator: "\n\n")
  }

  public static func markdown(
    title: String, details: [String], summary: String?, lines: [MeetingLine], recorder: String
  ) -> String {
    var sections = ["# " + title]
    if !details.isEmpty { sections.append(details.joined(separator: "\n")) }
    if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
      sections.append("## Summary")
      sections.append(summary)
    }
    sections.append("## Transcript")
    sections += lines.map { "**\($0.label(recorder: recorder))** · \(clock($0.seconds))\n\($0.text)" }
    return sections.joined(separator: "\n\n") + "\n"
  }

  /// A Teams chat or channel can be visible beside the call. Ignore multi-part navigation titles.
  public static func teamsTitle(_ titles: [String]) -> String? {
    let candidates = Set(titles.compactMap { title -> String? in
      var parts = title.components(separatedBy: " | ")
      guard parts.popLast() == "Microsoft Teams" else { return nil }
      if let first = parts.first, ["meeting", "møte", "call"].contains(first.lowercased()) {
        parts.removeFirst()
      }
      guard parts.count == 1, let subject = parts.first, !subject.isEmpty,
        subject.utf8.count <= 200, subject.rangeOfCharacter(from: .controlCharacters) == nil,
        !["chat", "teams", "calendar", "activity", "calls", "files", "settings", "kalender",
          "aktivitet", "anrop", "microsoft teams"].contains(subject.lowercased())
      else { return nil }
      return subject
    })
    return candidates.count == 1 ? candidates.first : nil
  }

  public static func availableFile(_ name: String, in folder: URL) -> URL {
    let first = folder.appendingPathComponent(name)
    var target = first
    var copy = 2
    while FileManager.default.fileExists(atPath: target.path) {
      target = folder.appendingPathComponent(
        first.deletingPathExtension().lastPathComponent + " \(copy).md")
      copy += 1
    }
    return target
  }

  public static func move(_ file: URL, to folder: URL) throws -> URL {
    if file.deletingLastPathComponent().resolvingSymlinksInPath().path
      == folder.resolvingSymlinksInPath().path { return file }
    let target = availableFile(file.lastPathComponent, in: folder)
    try FileManager.default.moveItem(at: file, to: target)
    return target
  }

  public static func title(app: String?) -> String {
    guard let app, !app.isEmpty, app != "Browser" else { return "Meeting" }
    return app + " meeting"
  }

  /// Only consume an explicit first-line title. Keep unstructured summaries intact.
  public static func parseSummary(_ reply: String) -> (title: String?, summary: String) {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = text.split(maxSplits: 1, whereSeparator: { $0.isNewline })
    guard parts.count == 2, parts[0].uppercased().hasPrefix("TITLE:") else {
      return (nil, text)
    }
    let summary = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
    let title = parts[0].dropFirst(6).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard !summary.isEmpty, title.count <= 80, title.utf8.count <= 200,
      title.contains(where: { $0.isLetter }),
      !["meeting", "meeting summary", "untitled", "møte"].contains(title.lowercased()),
      title.rangeOfCharacter(from: .controlCharacters) == nil
    else { return (nil, summary) }
    return (title, summary)
  }

  /// A file name that sorts by start time, such as `2026-12-13 14.30 Teams.md`.
  public static func fileName(
    started: Date, app: String?, topic: String? = nil, zone: TimeZone = .current
  ) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = "yyyy-MM-dd HH.mm"
    let words = (topic ?? app ?? "").split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    let name = words.isEmpty ? "Meeting" : words.joined(separator: " ")
    return formatter.string(from: started) + " " + String(name.prefix(topic == nil ? 40 : 80)) + ".md"
  }

  /// Sent to the text provider only when the user turned meeting summaries on.
  public static let summaryInstruction =
    """
    Summarize this meeting transcript in its original language. Start with exactly one plain line in
    the format TITLE: <specific topic in 3–8 words, at most 80 characters>. Name the main project,
    decision or subject in the transcript’s language. Avoid generic labels, participant names,
    Markdown and invented details. If there is no clear topic, omit the title line. On the following
    lines give a short overview, then decisions and action items as bullet points when there are
    any. The recorder is labeled by name or Me. Others is a shared audio track that may include
    several people, even in one turn. Speaker numbers are estimates within this meeting.
    Use a speaker’s name when clearly established, for example by a self-introduction.
    A name mentioned in conversation alone does not identify a speaker.
    Otherwise summarize the point without attribution. Avoid repeating the track label. Use only
    what the transcript says. Never invent names, dates or numbers.
    """
}

/// A meeting whose audio is still on disk: recording, waiting for transcription, or interrupted.
public struct MeetingRecord: Codable, Sendable, Equatable, Identifiable {
  public let id: UUID
  public let started: Date
  public let app: String?
  public let subject: String?
}

/// Meeting audio lives in its own folder until the transcript is safe. Then the folder is removed.
public struct MeetingStore: Sendable {
  private let root: URL
  public init(folder: URL) { root = folder }

  public func folder(_ record: MeetingRecord) -> URL {
    root.appendingPathComponent(record.id.uuidString, isDirectory: true)
  }
  /// Each track has its own file, so a stalled source cannot make the other one unreadable.
  public func audio(_ speaker: MeetingSpeaker, for record: MeetingRecord) -> URL {
    folder(record).appendingPathComponent(speaker == .me ? "microphone.mov" : "system.mov")
  }
  /// Capture time of the track's first sample in seconds, written beside the audio.
  public func start(_ speaker: MeetingSpeaker, for record: MeetingRecord) -> Double? {
    let marker = audio(speaker, for: record).appendingPathExtension("start")
    guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
    return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  public func create(app: String?, subject: String? = nil, started: Date = Date()) throws -> MeetingRecord {
    let record = MeetingRecord(id: UUID(), started: started, app: app, subject: subject)
    var location = folder(record)
    try FileManager.default.createDirectory(
      at: location, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    #if canImport(Darwin)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? location.setResourceValues(values)
    #endif
    try JSONEncoder().encode(record).write(
      to: location.appendingPathComponent("manifest.json"), options: .atomic)
    return record
  }

  /// Newest first. Folders without a readable manifest are left alone.
  public func unfinished() -> [MeetingRecord] {
    let folders =
      (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))
      ?? []
    return folders.compactMap { folder -> MeetingRecord? in
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
        let record = try? JSONDecoder().decode(MeetingRecord.self, from: data),
        record.id.uuidString == folder.lastPathComponent
      else { return nil }
      return record
    }.sorted { $0.started > $1.started }
  }

  /// Text of the turns transcribed so far, by `MeetingTurn.key`. It is removed with the audio.
  public func progress(for record: MeetingRecord) -> [String: String] {
    guard
      let data = try? Data(contentsOf: folder(record).appendingPathComponent("progress.json"))
    else { return [:] }
    return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
  }

  public func saveProgress(_ texts: [String: String], for record: MeetingRecord) throws {
    try JSONEncoder().encode(texts).write(
      to: folder(record).appendingPathComponent("progress.json"), options: .atomic)
  }

  public func remove(_ record: MeetingRecord) throws {
    let location = folder(record)
    if FileManager.default.fileExists(atPath: location.path) {
      try FileManager.default.removeItem(at: location)
    }
  }
}

/// Decides when an app holding the microphone looks like a call. It sees bundle IDs only.
public struct CallWatch: Sendable {
  public enum Event: Equatable, Sendable {
    case started(String)
    case ended(String)
    case resumed(String)
    case finished(String)
  }
  public struct Call: Equatable, Sendable {
    public let name: String
    /// Seconds the microphone must stay open before this counts as a call.
    public let hold: Double
  }
  private struct Sighting {
    var first: Double
    var last: Double
    var offered = false
    var ended = false
  }

  private static let known: [(prefix: String, call: Call)] = [
    ("com.microsoft.teams", Call(name: "Teams", hold: 3)),
    ("us.zoom.xos", Call(name: "Zoom", hold: 3)),
    ("com.apple.facetime", Call(name: "FaceTime", hold: 3)),
    ("com.cisco.webexmeetingsapp", Call(name: "Webex", hold: 3)),
    ("cisco-systems.spark", Call(name: "Webex", hold: 3)),
    ("com.tinyspeck.slackmacgap", Call(name: "Slack", hold: 5)),
    ("com.hnc.discord", Call(name: "Discord", hold: 5)),
    // Voice notes and dictation fields open the microphone briefly. Calls hold it.
    ("net.whatsapp.whatsapp", Call(name: "WhatsApp", hold: 20)),
    ("com.google.chrome", Call(name: "Browser", hold: 20)),
    ("com.microsoft.edgemac", Call(name: "Browser", hold: 20)),
    ("com.apple.safari", Call(name: "Browser", hold: 20)),
    ("com.apple.webkit", Call(name: "Browser", hold: 20)),
    ("company.thebrowser.browser", Call(name: "Browser", hold: 20)),
    ("com.brave.browser", Call(name: "Browser", hold: 20)),
    ("org.mozilla.firefox", Call(name: "Browser", hold: 20)),
  ]

  public static func call(for bundleID: String) -> Call? {
    let id = bundleID.lowercased()
    return known.first { id.hasPrefix($0.prefix) }?.call
  }

  private let own: String
  private var seen: [String: Sighting] = [:]
  public init(own: String) { self.own = own.lowercased() }

  /// `active` holds the bundle IDs of processes recording from an input device right now.
  public mutating func update(active: Set<String>, at time: Double) -> [Event] {
    var calls: [String: Call] = [:]
    for id in active {
      let lowered = id.lowercased()
      guard lowered != own, !lowered.hasPrefix(own + "."), let call = Self.call(for: id) else {
        continue
      }
      calls[call.name] = call
    }
    var events = [Event]()
    for (name, call) in calls {
      var sighting = seen[name] ?? Sighting(first: time, last: time)
      let away = time - sighting.last
      if sighting.ended {
        events.append(.resumed(name))
        sighting.ended = false
      }
      if !sighting.offered, away >= 60 {
        sighting = Sighting(first: time, last: time)
      } else if !sighting.offered, away > 5 {
        sighting.first = time
      }
      sighting.last = time
      if !sighting.offered, time - sighting.first >= call.hold {
        sighting.offered = true
        sighting.ended = false
        events.append(.started(name))
      }
      seen[name] = sighting
    }
    for (name, var sighting) in seen where calls[name] == nil {
      let away = time - sighting.last
      if away >= 30 {
        if sighting.offered { events.append(.finished(name)) }
        seen[name] = nil
        continue
      }
      if sighting.offered, !sighting.ended, away >= 10 {
        sighting.ended = true
        seen[name] = sighting
        events.append(.ended(name))
      }
    }
    return events.sorted { "\($0)" < "\($1)" }
  }
}

/// Transcription runs in order, independently of the microphone and the foreground controls.
/// Keep completed results until the recording UI is free to show them.
public struct MeetingJobs<State> {
  private var pending: [(id: UUID, state: State)] = []
  private var results: [State] = []

  public init() {}
  public var current: State? { pending.first?.state }
  public func contains(_ id: UUID) -> Bool { pending.contains { $0.id == id } }
  public func state(for id: UUID) -> State? { pending.first { $0.id == id }?.state }

  public mutating func enqueue(_ id: UUID, _ state: State) {
    pending.append((id, state))
  }

  public mutating func update(_ id: UUID, _ state: State) {
    guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
    pending[index].state = state
  }

  public mutating func finish(_ id: UUID, _ state: State) {
    guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
    pending.remove(at: index)
    results.append(state)
  }

  public mutating func nextResult() -> State? {
    results.isEmpty ? nil : results.removeFirst()
  }
}

public struct MeetingIndicator: Sendable {
  public let isCompact: Bool

  public init(prefersCompact: Bool, hasWarning: Bool) {
    isCompact = prefersCompact && !hasWarning
  }

  public func title(seconds: Int) -> String {
    (isCompact ? "" : "Meeting · ") + MeetingTranscript.clock(seconds)
  }
}
