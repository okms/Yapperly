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

@Test func liveRoutesRecordMeetingsWithTheSameProvidersBatchRoute() {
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
}

@Test func meetingRecordingsCanAskGeminiForVerbatimText() throws {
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

@Test func levelsMeasureEachTenthOfASecond() {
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
}

@Test func alternatingSpeakersBecomeOrderedTurns() {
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
}

@Test func speakerBleedIntoTheMicrophoneIsNotMyTurn() {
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
}

@Test func headphonesKeepEveryWordISayWhileOthersTalk() {
  let them = levels([(20, 0.3)])
  var me = [Float](repeating: 0.0005, count: 200)
  for frame in 50..<150 { me[frame] = 0.2 }
  let mine = MeetingTurns.detect(me: me, them: them).filter { $0.speaker == .me }
  #expect(mine.count == 1)
  #expect(mine[0].frames.lowerBound <= 50 && mine[0].frames.upperBound >= 150)
}

@Test func aShortInterjectionDoesNotSplitTheOtherSpeakersTurn() {
  let me = levels([(5, 0.2), (1, 0), (5, 0.2), (2, 0)])
  let them = levels([(5.2, 0), (0.6, 0.3), (7.2, 0)])
  let turns = MeetingTurns.detect(me: me, them: them)
  #expect(turns.map(\.speaker) == [.me, .them])
  #expect(turns[0].frames.lowerBound == 0 && turns[0].frames.upperBound >= 110)
  #expect(seconds(turns[1]).contains(5.5))
}

@Test func longMonologuesAndBusyDialoguesStayWithinRequestLimits() {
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

@Test func transcriptsNameSpeakersInTimeOrderAndSkipEmptyTurns() {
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
  #expect(markdown.contains("**Others** · 00:06\nHello. Shall we start?"))
  let bare = MeetingTranscript.markdown(title: "Meeting", details: [], summary: nil, lines: lines, recorder: "  ")
  #expect(!bare.contains("Summary") && bare.hasPrefix("# Meeting\n\n## Transcript\n\n**Me** · 00:00"))
  #expect(MeetingTranscript.lines([]).isEmpty)
}

@Test func unfinishedMeetingRecordingsSurviveARelaunchUntilRemoved() throws {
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

@Test func laterStartingTracksArePaddedOntoOneTimeline() {
  #expect(MeetingAudio.leadingSilence(start: 12.5, earliest: 10) == 80_000)
  #expect(MeetingAudio.leadingSilence(start: 10, earliest: 10) == 0)
  #expect(MeetingAudio.leadingSilence(start: nil, earliest: 10) == 0)
  // A corrupt marker never asks for hours of silence.
  #expect(MeetingAudio.leadingSilence(start: 99_999, earliest: 10) == 0)
}

@Test func callsAreOfferedOnceAfterTheAppHoldsTheMicrophone() {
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
  #expect(watch.update(active: teams, at: 50).isEmpty)
  #expect(watch.update(active: teams, at: 60).isEmpty)
  #expect(watch.update(active: [], at: 70).isEmpty)
  #expect(watch.update(active: [], at: 140).isEmpty)
  #expect(watch.update(active: teams, at: 141).isEmpty)
  #expect(watch.update(active: teams, at: 145) == [.started("Teams")])
}

@Test func dictationFieldsAndUnknownAppsAreNotCalls() {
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

@Test func meetingTurnsAreTranscribedInOrderWithBoundedUploads() async throws {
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
}

@Test func aRetriedMeetingSkipsTurnsThatAlreadyHaveText() async throws {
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

@Test func aFailingMeetingUploadIsRetriedBeforeTheMeetingFails() async throws {
  let turns = meetingTurns(2)
  let calls = MeetingCalls()
  let parts = try await MeetingTranscriber.run(
    turns, concurrent: 1, attempts: 3, pause: { _ in },
    finished: { _, text, done in await calls.report("\(done):\(text)") }
  ) { turn in
    let attempt = await calls.begin(turn)
    await calls.end()
    if turn == turns[0], attempt < 3 { throw Problem("Provider quota or rate limit reached.") }
    return "ok"
  }
  #expect(parts.map(\.1) == ["ok", "ok"])
  #expect(await calls.asked.count == 4)
  #expect(await calls.reported == ["1:ok", "2:ok"])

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

@Test func transcribedTurnsOfAnInterruptedMeetingAreKeptWithItsAudio() throws {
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

@Test func meetingTranscriptFilesAreNamedByStartTimeAndApp() throws {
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
  #expect(MeetingTranscript.title(app: "Teams") == "Teams meeting")
  #expect(MeetingTranscript.title(app: "Browser") == "Meeting")
  #expect(MeetingTranscript.title(app: nil) == "Meeting")
}
