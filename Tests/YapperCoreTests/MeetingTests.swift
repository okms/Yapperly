import Foundation
import Testing
@testable import YapperCore

/// Builds 100 ms level frames from `(seconds, level)` spans.
private func levels(_ spans: [(Double, Float)]) -> [Float] {
  spans.flatMap { Array(repeating: $0.1, count: Int(($0.0 * 10).rounded())) }
}

private func seconds(_ turn: MeetingTurn) -> ClosedRange<Double> {
  Double(turn.frames.lowerBound) / 10...Double(turn.frames.upperBound) / 10
}

@Test func meetingBatchRoutingAndVerbatimRequests() throws {
  #expect(Route.live.recorded == .batch)
  #expect(Route.openAILive.recorded == .openAIBatch)
  #expect(Route.xaiLive.recorded == .xaiBatch)
  #expect(Route.deepgramLive.recorded == .deepgramBatch)
  for route in [Route.batch, .openAIBatch, .xaiBatch, .deepgramBatch, .compatible, .apple] {
    #expect(route.recorded == route)
  }
  for route in Route.allCases {
    #expect(!route.recorded.isLive)
    #expect(route.recorded.provider == route.provider)
  }

  let pcm = Data([1, 2, 3, 4])
  let request = try Wire.recording(
    .batch, model: "gemini-transcribe-1", base: "", languages: ["nb-NO"], pcm: pcm, smart: false)
  let body = try #require(request.httpBody)
  let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  let config = try #require(json["generation_config"] as? [String: Any])
  let speech = try #require(config["transcription_config"] as? [String: Any])
  // A spoken "delete that" in a meeting is content, not an editing command.
  #expect(speech["mode"] == nil)
  #expect(speech["language_codes"] as? [String] == ["nb-NO"])
}

@Test func meetingAudioLevelsAndAlignment() {
  var pcm = Data(count: MeetingAudio.frameSamples * 2 * 3)
  pcm.withUnsafeMutableBytes { raw in
    let samples = raw.bindMemory(to: Int16.self)
    for index in MeetingAudio.frameSamples..<(MeetingAudio.frameSamples * 2) {
      samples[index] = Int16(index.isMultiple(of: 2) ? 16_384 : -16_384).littleEndian
    }
  }
  // A trailing partial frame still counts.
  pcm.append(Data(count: 10))
  let measured = MeetingAudio.levels(pcm)
  #expect(measured.count == 4)
  #expect(measured[0] == 0 && measured[2] == 0 && measured[3] == 0)
  #expect(abs(measured[1] - 0.5) < 0.001)
  #expect(MeetingAudio.levels(Data()).isEmpty)
  #expect(MeetingAudio.bytes(for: 1..<3, in: pcm.count) == 3_200..<9_600)
  #expect(MeetingAudio.bytes(for: 2..<9, in: pcm.count) == 6_400..<9_610)
  #expect(MeetingAudio.bytes(for: 8..<9, in: pcm.count).isEmpty)

  #expect(MeetingAudio.leadingSilence(start: 12.5, earliest: 10) == 80_000)
  #expect(MeetingAudio.leadingSilence(start: 10, earliest: 10) == 0)
  #expect(MeetingAudio.leadingSilence(start: nil, earliest: 10) == 0)
  // A corrupt marker never asks for hours of silence.
  #expect(MeetingAudio.leadingSilence(start: 99_999, earliest: 10) == 0)
}

@Test func speakerTurnOrderingGroupingAndLimits() {
  let me = levels([(5, 0.2), (6, 0), (5, 0.2), (2, 0)])
  let them = levels([(6, 0), (4, 0.3), (8, 0)])
  let turns = MeetingTurns.detect(me: me, them: them)
  #expect(turns.map(\.speaker) == [.me, .them, .me])
  #expect(seconds(turns[0]).contains(2.5) && !seconds(turns[0]).contains(7))
  #expect(seconds(turns[1]).contains(8) && !seconds(turns[1]).contains(4))
  #expect(seconds(turns[2]).contains(13))
  // Padding keeps word edges but never runs past the recording.
  #expect(turns[0].frames.lowerBound == 0)
  #expect(turns.allSatisfy { $0.frames.upperBound <= me.count })
  #expect(MeetingTurns.detect(me: levels([(30, 0)]), them: levels([(30, 0)])).isEmpty)
  #expect(MeetingTurns.detect(me: [], them: []).isEmpty)

  do {
    let me = levels([(5, 0.2), (1, 0), (5, 0.2), (2, 0)])
    let them = levels([(5.2, 0), (0.6, 0.3), (7.2, 0)])
    let turns = MeetingTurns.detect(me: me, them: them)
    #expect(turns.map(\.speaker) == [.me, .them])
    #expect(turns[0].frames.lowerBound == 0 && turns[0].frames.upperBound >= 110)
    #expect(seconds(turns[1]).contains(5.5))
  }

  do {
    // Twelve minutes without a pause still becomes uploads of five minutes or less.
    let monologue = MeetingTurns.detect(me: levels([(720, 0.2)]), them: levels([(720, 0)]))
    #expect(monologue.count == 3)
    #expect(monologue.allSatisfy { $0.frames.count <= MeetingTurns.longestTurn + 6 })
    #expect(monologue.first?.frames.lowerBound == 0 && monologue.last?.frames.upperBound == 7_200)

    // Rapid exchanges merge until the request count fits.
    var me = [(Double, Float)]()
    var them = [(Double, Float)]()
    for _ in 0..<100 {
      me += [(3, 0.2), (5, 0)]
      them += [(4, 0), (3, 0.3), (1, 0)]
    }
    let busy = MeetingTurns.detect(me: levels(me), them: levels(them))
    #expect(busy.count == 200)
    let bounded = MeetingTurns.detect(me: levels(me), them: levels(them), limit: 40)
    #expect(bounded.count <= 40 && !bounded.isEmpty)
    #expect(bounded.contains { $0.speaker == .me } && bounded.contains { $0.speaker == .them })
    #expect(bounded == bounded.sorted { $0.frames.lowerBound < $1.frames.lowerBound })
  }
}

@Test func microphoneSpeechWithAndWithoutSpeakerBleed() {
  // Laptop speakers: the microphone hears the others at a third of their level.
  let them = levels([(2, 0), (20, 0.3), (2, 0)])
  let bleed = them.map { $0 * 0.33 + 0.0005 }
  #expect(MeetingTurns.detect(me: bleed, them: them).map(\.speaker) == [.them])

  // Talking over them stands out above the measured bleed.
  var overlapping = bleed
  for frame in 100..<140 { overlapping[frame] += 0.4 }
  let turns = MeetingTurns.detect(me: overlapping, them: them)
  let mine = turns.filter { $0.speaker == .me }
  #expect(mine.count == 1)
  #expect(seconds(mine[0]).contains(12) && !seconds(mine[0]).contains(6))

  do {
    let them = levels([(20, 0.3)])
    var me = [Float](repeating: 0.0005, count: 200)
    for frame in 50..<150 { me[frame] = 0.2 }
    let mine = MeetingTurns.detect(me: me, them: them).filter { $0.speaker == .me }
    #expect(mine.count == 1)
    #expect(mine[0].frames.lowerBound <= 50 && mine[0].frames.upperBound >= 150)
  }
}

@Test func transcriptContentsAndFileNames() throws {
  let parts: [(MeetingTurn, String)] = [
    (MeetingTurn(speaker: .me, frames: 0..<50), " Hi all. "),
    (MeetingTurn(speaker: .them, frames: 60..<100), "Hello."),
    (MeetingTurn(speaker: .them, frames: 110..<150), "Shall we start?"),
    (MeetingTurn(speaker: .me, frames: 160..<170), "  "),
    (MeetingTurn(speaker: .me, frames: 37_250..<37_300), "Thanks."),
  ]
  let lines = MeetingTranscript.lines(parts)
  #expect(
    lines == [
      MeetingLine(speaker: .me, seconds: 0, text: "Hi all."),
      MeetingLine(speaker: .them, seconds: 6, text: "Hello. Shall we start?"),
      MeetingLine(speaker: .me, seconds: 3_725, text: "Thanks."),
    ])
  #expect(
    MeetingTranscript.plain(lines, recorder: " Alex Lee ")
      == "Alex Lee · 00:00\nHi all.\n\nOthers · 00:06\nHello. Shall we start?\n\nAlex Lee · 1:02:05\nThanks.")
  let markdown = MeetingTranscript.markdown(
    title: "Teams meeting", details: ["Duration 1:02:10"], summary: "Short call.", lines: lines, recorder: "Alex Lee")
  #expect(markdown.contains("**Alex Lee** · 00:00"))
  #expect(markdown.hasPrefix("# Teams meeting\n\nDuration 1:02:10\n\n## Summary\n\nShort call.\n\n## Transcript\n\n"))
  #expect(MeetingTranscript.summaryInstruction.contains("self-introduction"))
  #expect(MeetingTranscript.summaryInstruction.contains("TITLE:"))
  #expect(markdown.contains("**Others** · 00:06\nHello. Shall we start?"))
  let bare = MeetingTranscript.markdown(title: "Meeting", details: [], summary: nil, lines: lines, recorder: "  ")
  #expect(!bare.contains("Summary") && bare.hasPrefix("# Meeting\n\n## Transcript\n\n**Me** · 00:00"))
  #expect(MeetingTranscript.lines([]).isEmpty)

  let zone = try #require(TimeZone(identifier: "Europe/Oslo"))
  let started = Date(timeIntervalSince1970: 1_797_168_600)  // 2026-12-13 14:30 in Oslo
  #expect(
    MeetingTranscript.fileName(started: started, app: "Teams", zone: zone)
      == "2026-12-13 14.30 Teams.md")
  #expect(
    MeetingTranscript.fileName(started: started, app: nil, zone: zone)
      == "2026-12-13 14.30 Meeting.md")
  #expect(
    MeetingTranscript.fileName(started: started, app: "A/B: C", zone: zone)
      == "2026-12-13 14.30 A B C.md")
  let result = MeetingTranscript.parseSummary("TITLE: Plan for vårens lansering\r\n\r\n## Oversikt\nTekst")
  #expect(result.title == "Plan for vårens lansering")
  #expect(result.summary == "## Oversikt\nTekst")
  #expect(MeetingTranscript.fileName(started: started, app: "Teams", topic: result.title, zone: zone)
    == "2026-12-13 14.30 Plan for vårens lansering.md")
  let unstructured = "## Overview\nA decision was made."
  #expect(MeetingTranscript.parseSummary(unstructured).summary == unstructured)
  #expect(MeetingTranscript.parseSummary("TITLE: Meeting\nDetails").title == nil)
  #expect(MeetingTranscript.parseSummary("TITLE: " + String(repeating: "x", count: 81) + "\nDetails").summary == "Details")
  #expect(MeetingTranscript.fileName(started: started, app: nil, topic: "../Budget: Q2", zone: zone)
    == "2026-12-13 14.30 Budget Q2.md")
  #expect(MeetingTranscript.title(app: "Teams") == "Teams meeting")
  #expect(MeetingTranscript.title(app: "Browser") == "Meeting")
  #expect(MeetingTranscript.title(app: nil) == "Meeting")
}

@Test func unfinishedMeetingsPreserveAudioAndProgress() throws {
  do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingStore(folder: root)
    #expect(store.unfinished().isEmpty)
    let first = try store.create(app: "Teams", started: Date(timeIntervalSince1970: 100))
    let second = try store.create(app: nil, started: Date(timeIntervalSince1970: 200))
    #expect(FileManager.default.fileExists(atPath: store.folder(first).path))
    #expect(store.audio(.them, for: first).lastPathComponent == "system.mov")
    #expect(store.audio(.me, for: first).lastPathComponent == "microphone.mov")
    // A fresh process sees both, newest first, without any in-memory state.
    let reopened = MeetingStore(folder: root)
    #expect(reopened.unfinished().map(\.id) == [second.id, first.id])
    #expect(reopened.unfinished().last?.app == "Teams")

    try Data("12.5".utf8).write(to: store.audio(.me, for: first).appendingPathExtension("start"))
    try Data("10".utf8).write(to: store.audio(.them, for: first).appendingPathExtension("start"))
    #expect(store.start(.me, for: first) == 12.5)
    #expect(store.start(.them, for: first) == 10)
    #expect(store.start(.me, for: second) == nil)

    try reopened.remove(first)
    #expect(reopened.unfinished().map(\.id) == [second.id])
    #expect(!FileManager.default.fileExists(atPath: store.folder(first).path))
    // Stray folders without a readable manifest are ignored, not offered.
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("junk"), withIntermediateDirectories: true)
    #expect(reopened.unfinished().map(\.id) == [second.id])
  }

  do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingStore(folder: root)
    let record = try store.create(app: "Teams")
    #expect(store.progress(for: record).isEmpty)
    try store.saveProgress(["Me:0-50": "Hello", "Them:60-90": ""], for: record)
    #expect(store.progress(for: record) == ["Me:0-50": "Hello", "Them:60-90": ""])
    try store.remove(record)
    #expect(store.progress(for: record).isEmpty)
  }
}

@Test func callOfferEligibilityAndTiming() {
  var watch = CallWatch(own: "org.yapperly.Yapperly")
  let teams: Set<String> = ["com.microsoft.teams2.modulehost"]
  #expect(watch.update(active: teams, at: 0).isEmpty)
  #expect(watch.update(active: teams, at: 2).isEmpty)
  #expect(watch.update(active: teams, at: 3.5) == [.started("Teams")])
  #expect(watch.update(active: teams, at: 30).isEmpty)
  // A brief gap is not the end of the call.
  #expect(watch.update(active: [], at: 32).isEmpty)
  #expect(watch.update(active: teams, at: 34).isEmpty)
  #expect(watch.update(active: [], at: 40).isEmpty)
  #expect(watch.update(active: [], at: 46) == [.ended("Teams")])
  // The same call is not offered again right away, but a later one is.
  #expect(watch.update(active: teams, at: 50) == [.resumed("Teams")])
  #expect(watch.update(active: teams, at: 60).isEmpty)
  #expect(watch.update(active: [], at: 70) == [.ended("Teams")])
  #expect(watch.update(active: [], at: 140) == [.finished("Teams")])
  #expect(watch.update(active: teams, at: 141).isEmpty)
  #expect(watch.update(active: teams, at: 145) == [.started("Teams")])

  do {
    var watch = CallWatch(own: "org.yapperly.Yapperly")
    // Yapperly's own dictation and unknown apps never count.
    let noise: Set<String> = ["org.yapperly.Yapperly", "com.example.recorder"]
    for time in stride(from: 0.0, to: 120, by: 2) {
      #expect(watch.update(active: noise, at: time).isEmpty)
    }
    // A browser voice field opens the microphone briefly. A call holds it.
    let browser: Set<String> = ["com.google.Chrome.helper"]
    #expect(watch.update(active: browser, at: 200).isEmpty)
    #expect(watch.update(active: browser, at: 210).isEmpty)
    #expect(watch.update(active: [], at: 212).isEmpty)
    // The watcher polls every two seconds. An interrupted hold starts over.
    for time in stride(from: 300.0, to: 320, by: 2) {
      #expect(watch.update(active: browser, at: time).isEmpty)
    }
    #expect(watch.update(active: browser, at: 320) == [.started("Browser")])
    #expect(CallWatch.call(for: "us.zoom.xos")?.name == "Zoom")
    #expect(CallWatch.call(for: "com.apple.Notes") == nil)
  }
}

private actor MeetingCalls {
  private(set) var running = 0
  private(set) var peak = 0
  private(set) var asked: [MeetingTurn] = []
  private(set) var reported: [String] = []
  func begin(_ turn: MeetingTurn) -> Int {
    running += 1
    peak = max(peak, running)
    asked.append(turn)
    return asked.filter { $0 == turn }.count
  }
  func end() { running -= 1 }
  func report(_ text: String) { reported.append(text) }
}

private func meetingTurns(_ count: Int) -> [MeetingTurn] {
  (0..<count).map {
    MeetingTurn(speaker: $0 % 2 == 0 ? .me : .them, frames: ($0 * 100)..<($0 * 100 + 50))
  }
}

@Test func orderedMeetingUploadsWithRetriesAndResume() async throws {
  let turns = meetingTurns(8)
  let calls = MeetingCalls()
  let parts = try await MeetingTranscriber.run(turns, concurrent: 3) { turn in
    _ = await calls.begin(turn)
    try await Task.sleep(for: .milliseconds(10))
    await calls.end()
    return "t\(turn.frames.lowerBound)"
  }
  #expect(parts.map(\.0) == turns)
  #expect(parts.map(\.1) == turns.map { "t\($0.frames.lowerBound)" })
  #expect(await calls.peak <= 3)
  #expect(await calls.peak > 1)

  do {
    let turns = meetingTurns(3)
    let calls = MeetingCalls()
    let parts = try await MeetingTranscriber.run(
      turns, known: [turns[0].key: "kept", turns[2].key: ""]
    ) { turn in
      _ = await calls.begin(turn)
      await calls.end()
      return "new"
    }
    #expect(parts.map(\.1) == ["kept", "new", ""])
    #expect(await calls.asked == [turns[1]])
    #expect(turns[0].key != turns[1].key)
    #expect(MeetingTurn(speaker: .me, frames: 0..<50).key == turns[0].key)
  }

  do {
    let turns = meetingTurns(2)
    let calls = MeetingCalls()
    let parts = try await MeetingTranscriber.run(
      turns, concurrent: 1, attempts: 3, pause: { seconds in await calls.report("wait: \(seconds)") },
      finished: { _, text, done in await calls.report("\(done):\(text)") }
    ) { turn in
      let attempt = await calls.begin(turn)
      await calls.end()
      if turn == turns[0], attempt < 3 { throw Client.throttle(Data(), retryAfter: nil) }
      return "ok"
    }
    #expect(parts.map(\.1) == ["ok", "ok"])
    #expect(await calls.asked.count == 4)
    #expect(await calls.reported == ["wait: 60", "wait: 120", "1:ok", "wait: 6", "2:ok"])

    let stubborn = MeetingCalls()
    await #expect(throws: Problem.self) {
      _ = try await MeetingTranscriber.run(
        turns, concurrent: 1, attempts: 2, pause: { _ in },
        finished: { _, text, _ in await stubborn.report(text) }
      ) { turn in
        _ = await stubborn.begin(turn)
        await stubborn.end()
        if turn == turns[1] { throw Problem("Provider returned HTTP 500.") }
        return "first"
      }
    }
    // The finished turn was reported, so a retry does not pay for it again.
    #expect(await stubborn.reported == ["first"])
    #expect(await stubborn.asked.count == 3)
  }
}

@Test func meetingBatchesTrimSilenceWithoutCrossingSpeakersOrSavedProgress() {
  let first = MeetingTurn(speaker: .me, frames: 0..<20)
  let second = MeetingTurn(speaker: .me, frames: 40..<45)
  let other = MeetingTurn(speaker: .them, frames: 48..<51)
  let last = MeetingTurn(speaker: .me, frames: 53..<60)
  let turns = [first, second, other, last]
  let plan = MeetingBatch.plan(turns, known: [:])
  #expect(plan.map(\.turn) == [MeetingTurn(speaker: .me, frames: 0..<45), other, last])
  #expect(MeetingBatch.plan(turns, known: [second.key: ""]).map(\.turn) == turns)
  #expect(MeetingBatch.plan(turns, known: [plan[0].turn.key: "saved"]).map(\.turn) == plan.map(\.turn))
  let distant = MeetingTurn(speaker: .me, frames: 2990..<3010)
  #expect(MeetingBatch.plan([first, distant], known: [:]).count == 2)
  let frame = MeetingAudio.frameSamples * 2
  var track = Data(repeating: 0, count: frame * 45)
  track.replaceSubrange(0..<frame, with: Data(repeating: 5, count: frame))
  track.replaceSubrange(frame * 20..<frame * 40, with: Data(repeating: 8, count: frame * 20))
  track.replaceSubrange(frame * 40..<frame * 45, with: Data(repeating: 9, count: frame * 5))
  let audio = plan[0].audio(from: track, lead: 0)
  #expect(audio.count == frame * 10)
  #expect(audio.first == 5 && audio.last == 9 && !audio.contains(8))
  #expect(plan[0].audio(from: track, lead: 50).isEmpty)
}

@Test func meetingRateLimitsRespectServerHintsAndStopOnExhaustedQuota() async throws {
  let date = "Thu, 01 Jan 1970 00:01:30 GMT"
  #expect(Client.throttle(Data(), retryAfter: date, now: Date(timeIntervalSince1970: 0)).reason
    == .rateLimited(retryAfter: 90))
  let hint = Data(#"{"error":{"details":[{"retryDelay":"31.2s"}]}}"#.utf8)
  #expect(Client.throttle(hint, retryAfter: nil).reason == .rateLimited(retryAfter: 32))
  let calls = MeetingCalls()
  let turns = meetingTurns(2)
  _ = try await MeetingTranscriber.run(
    turns, pause: { seconds in await calls.report(String(seconds)) }
  ) { turn in
    let attempt = await calls.begin(turn)
    await calls.end()
    if turn == turns[0], attempt == 1 { throw Client.throttle(Data(), retryAfter: "74") }
    return "ok"
  }
  #expect(await calls.reported == ["74", "6"])
  #expect(await calls.asked == [turns[0], turns[0], turns[1]])
  for failure in [
    Client.throttle(Data(#"{"error":{"code":"insufficient_quota"}}"#.utf8), retryAfter: nil),
    Client.throttle(Data(#"{"error":{"details":[{"violations":[{"quotaId":"RequestsPerDay"}]}]}}"#.utf8), retryAfter: nil),
    Client.throttle(Data(), retryAfter: "3600")
  ] {
    await #expect(throws: Problem.self) {
      _ = try await MeetingTranscriber.run(turns, pause: { _ in Issue.record("Unexpected retry") }) {
        _ in throw failure
      }
    }
  }
}

@Test func meetingPanelStaysOnTheVisibleDisplayWhenItGrowsOrMoves() {
  let visible = CGRect(x: -1440, y: 40, width: 1440, height: 840)
  let size = CGSize(width: 560, height: 92)
  for corner in [CGPoint(x: -1270, y: 64), CGPoint(x: 20, y: 920), CGPoint(x: -900, y: 0)] {
    let frame = MacPanelGeometry.meetingFrame(size: size, corner: corner, visible: visible)
    #expect(visible.insetBy(dx: 8, dy: 8).contains(frame))
    #expect(frame.size == size)
  }
  let frame = MacPanelGeometry.meetingFrame(size: size, corner: CGPoint(x: -50, y: 800), visible: visible)
  #expect(frame.maxX == -50 && frame.maxY == 800)
}

@Test func meetingEndAllowsReconnectionAndRearmsForNextCall() {
  var watch = CallWatch(own: "org.yapperly.Yapperly")
  let zoom: Set<String> = ["us.zoom.xos"]
  _ = watch.update(active: zoom, at: 0)
  #expect(watch.update(active: zoom, at: 4) == [.started("Zoom")])
  #expect(watch.update(active: [], at: 14) == [.ended("Zoom")])
  #expect(watch.update(active: zoom, at: 24) == [.resumed("Zoom")])
  #expect(watch.update(active: [], at: 34) == [.ended("Zoom")])
  #expect(watch.update(active: [], at: 54) == [.finished("Zoom")])
  #expect(watch.update(active: zoom, at: 56).isEmpty)
  #expect(watch.update(active: zoom, at: 60) == [.started("Zoom")])
}

@Test func teamsWindowTitleSkipsChatsAndAmbiguousMeetings() {
  let chat = "Chat | Project updates | Microsoft Teams"
  #expect(MeetingTranscript.teamsTitle([chat, "Microsoft Teams"]) == nil)
  #expect(MeetingTranscript.teamsTitle([chat, "Planning | Microsoft Teams"]) == "Planning")
  #expect(MeetingTranscript.teamsTitle(["Meeting | Budget | Microsoft Teams"]) == "Budget")
  #expect(MeetingTranscript.teamsTitle(["A | Microsoft Teams", "B | Microsoft Teams"]) == nil)
}

@Test func movingMeetingTranscriptPreservesExistingFiles() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appendingPathComponent("archive")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let source = root.appendingPathComponent("Call.md")
  let other = folder.appendingPathComponent("Call.md")
  try Data("new".utf8).write(to: source)
  try Data("existing".utf8).write(to: other)
  let moved = try MeetingTranscript.move(source, to: folder)
  #expect(moved.lastPathComponent == "Call 2.md")
  #expect(try String(contentsOf: other, encoding: .utf8) == "existing")
  #expect(try String(contentsOf: moved, encoding: .utf8) == "new")
  #expect(!FileManager.default.fileExists(atPath: source.path))
  #expect(try MeetingTranscript.move(moved, to: folder) == moved)
}

@Test func meetingNamesOnlyClearShortIntroductions() {
  func label(_ text: String) -> String {
    MeetingTranscript.plain([MeetingLine(speaker: .them, seconds: 0, text: text)], recorder: "Me")
  }
  #expect(label("Hi, my name is Alex Lee.").hasPrefix("Alex Lee · "))
  #expect(label("Hei, jeg heter Kari.").hasPrefix("Kari · "))
  #expect(label("Alex said hello.").hasPrefix("Others · "))
  #expect(label("My name is Alex. Hi, my name is Pat.").hasPrefix("Others · "))
}

@Test func diarizationKeepsVoiceIdentityAcrossTurnsAndResume() throws {
  let remote = MeetingTurn(speaker: .them, frames: 10..<140)
  let me = MeetingTurn(speaker: .me, frames: 145..<160)
  let later = MeetingTurn(speaker: .them, frames: 170..<220)
  let segments = [
    MeetingVoice(id: "B", start: 0, end: 5),
    MeetingVoice(id: "A", start: 5, end: 13),
    MeetingVoice(id: "B", start: 16, end: 21),
  ]
  let turns = MeetingVoice.assign(segments, to: [remote, me, later], lead: 10)
  #expect(turns.map(\.frames) == [10..<60, 60..<140, 145..<160, 170..<220])
  #expect(turns.map(\.voice) == [1, 2, nil, 1])
  let batches = MeetingBatch.plan(turns, known: [:])
  #expect(batches.count == 4)
  let lines = MeetingTranscript.lines(batches.map { ($0.turn, "Hello") })
  let output = MeetingTranscript.markdown(title: "Test", details: [], summary: nil, lines: lines, recorder: "Alex")
  #expect(output.contains("**Speaker 1** · 00:01"))
  #expect(output.contains("**Speaker 2** · 00:06"))
  #expect(output.contains("**Alex** · 00:14"))
  #expect(output.contains("**Speaker 1** · 00:17"))
  #expect(MeetingTranscript.plain(lines, recorder: "Alex").contains("Speaker 2 · 00:06"))
  #expect(try JSONDecoder().decode([MeetingVoice].self, from: JSONEncoder().encode(segments)) == segments)
  #expect(MeetingVoice.assign([], to: [remote, me], lead: 0) == [remote, me])
}

@Test func diarizationNeverDuplicatesAudioOrForcesNamesOnAmbiguousPassages() {
  let turn = MeetingTurn(speaker: .them, frames: 0..<100)
  let voices = [
    MeetingVoice(id: "A", start: 0, end: 5),
    MeetingVoice(id: "B", start: 4, end: 9),
    MeetingVoice(id: "A", start: 8.5, end: 8.6),
  ]
  let result = MeetingVoice.assign(voices, to: [turn], lead: 0)
  #expect(result.map(\.voice) == [1, 2])
  #expect(result.flatMap(\.frames) == Array(turn.frames))
  #expect(MeetingVoice.assign(voices, to: [turn], lead: 200) == [turn])
}

@Test func backToBackMeetingsKeepBackgroundProgressAndEveryResult() {
  var jobs = MeetingJobs<String>()
  let first = UUID()
  let second = UUID()
  jobs.enqueue(first, "Preparing first")
  jobs.update(first, "First half done")
  #expect(jobs.current == "First half done")
  jobs.enqueue(second, "Waiting for first")
  #expect(jobs.current == "First half done")
  jobs.finish(first, "First saved")
  jobs.update(first, "Stale progress")
  #expect(jobs.current == "Waiting for first")
  #expect(!jobs.contains(first) && jobs.contains(second))
  jobs.finish(second, "Second failed")
  #expect(jobs.current == nil)
  #expect(jobs.nextResult() == "First saved")
  #expect(jobs.nextResult() == "Second failed")
  #expect(jobs.nextResult() == nil)
}

@Test func meetingFollowsInputChangesDuringCapture() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let capture = try String(contentsOf: root.appendingPathComponent("MacExtras/MacMeeting.swift"), encoding: .utf8)
  let session = try String(contentsOf: root.appendingPathComponent("Mac/MacMeetingSession.swift"), encoding: .utf8)
  #expect(capture.contains("try await stream.updateConfiguration("))
  #expect(session.contains("onMicrophoneChanged:"))
}

@Test func compactMeetingIndicatorKeepsTimeAndRevealsWarnings() {
  let compact = MeetingIndicator(prefersCompact: true, hasWarning: false)
  #expect(compact.isCompact)
  #expect(compact.title(seconds: 175) == "02:55")
  #expect(compact.title(seconds: 3601) == "1:00:01")
  let warning = MeetingIndicator(prefersCompact: true, hasWarning: true)
  #expect(!warning.isCompact)
  #expect(warning.title(seconds: 175) == "Meeting · 02:55")
  #expect(!MeetingIndicator(prefersCompact: false, hasWarning: false).isCompact)
}
