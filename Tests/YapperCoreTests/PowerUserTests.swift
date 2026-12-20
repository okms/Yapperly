import Foundation
import Testing
@testable import YapperCore

// MARK: - Helpers

// Macs refuse files that ask for complete protection while the screen is locked, so TakeStore-
// backed tests skip there instead of failing (same probe as StudioTests).
private let protectedFilesWritable: Bool = {
  let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: probe) }
  return (try? Data([0]).write(to: probe, options: [.atomic, .completeFileProtection])) != nil
}()

private func utcCalendar() -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  return calendar
}

/// 16-bit signed little-endian mono PCM, as produced by the recorder.
private func pcmData(_ samples: [Int16]) -> Data {
  var data = Data(capacity: samples.count * 2)
  for sample in samples {
    let bits = UInt16(bitPattern: sample)
    data.append(UInt8(truncatingIfNeeded: bits))
    data.append(UInt8(truncatingIfNeeded: bits >> 8))
  }
  return data
}

private func jsonRPC(_ line: String?) throws -> [String: Any] {
  let line = try #require(line)
  let json = try JSONSerialization.jsonObject(with: Data(line.utf8))
  return try #require(json as? [String: Any])
}

private func toolNames(_ response: [String: Any]) -> [String] {
  let tools = (response["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
  return tools.compactMap { $0["name"] as? String }
}

private func errorCode(_ response: [String: Any]) -> Int? {
  (response["error"] as? [String: Any])?["code"] as? Int
}

private func errorMessage(_ response: [String: Any]) -> String? {
  (response["error"] as? [String: Any])?["message"] as? String
}

private func contentText(_ response: [String: Any]) throws -> String {
  let result = try #require(response["result"] as? [String: Any])
  let content = try #require(result["content"] as? [[String: Any]])
  return try #require(content.first?["text"] as? String)
}

private func searchResults(_ response: [String: Any]) throws -> [[String: Any]] {
  let text = try contentText(response)
  let data = try #require(text.data(using: .utf8))
  return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
}

private func objectJSON(_ text: String) throws -> [String: Any] {
  let data = try #require(text.data(using: .utf8))
  return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

// MARK: - MediaDucking

@Test func duckingHonorsModeFinitenessAndFloor() {
  #expect(MediaDuckingCalculator.targetVolume(current: 0.8, mode: .off) == nil)
  #expect(MediaDuckingCalculator.targetVolume(current: 0.05, mode: .lowerVolume) == nil)
  #expect(MediaDuckingCalculator.targetVolume(current: 0.04, mode: .lowerVolume) == nil)
  #expect(MediaDuckingCalculator.targetVolume(current: .nan, mode: .lowerVolume) == nil)
  #expect(MediaDuckingCalculator.targetVolume(current: .infinity, mode: .lowerVolume) == nil)
  #expect(MediaDuckingCalculator.targetVolume(current: -.infinity, mode: .lowerVolume) == nil)
}

@Test func duckingScalesToFactorAndHonorsFloor() throws {
  #expect(MediaDuckingCalculator.targetVolume(current: 0.8, mode: .lowerVolume) == 0.2)
  #expect(MediaDuckingCalculator.targetVolume(current: 1, mode: .lowerVolume) == 0.25)
  // 0.1 * 0.25 lands under the floor and is clamped back up to it.
  #expect(MediaDuckingCalculator.targetVolume(current: 0.1, mode: .lowerVolume) == 0.05)
  // Out-of-range current is clamped to 1 before ducking.
  #expect(MediaDuckingCalculator.targetVolume(current: 5, mode: .lowerVolume) == 0.25)
  // A tiny factor is clamped up to 0.05; the floor still wins over the product.
  #expect(MediaDuckingCalculator.targetVolume(current: 0.8, mode: .lowerVolume, factor: 0) == 0.05)
  // An oversized factor is clamped down to 0.9 instead of amplifying playback.
  let loud = try #require(MediaDuckingCalculator.targetVolume(current: 0.8, mode: .lowerVolume, factor: 2))
  #expect(abs(loud - 0.72) < 0.0001)
}

@Test func restoreOnlyWhenVolumeUnchanged() {
  #expect(MediaDuckingCalculator.shouldRestore(current: 0.2, expectedDucked: 0.21))
  #expect(MediaDuckingCalculator.shouldRestore(current: 0.21, expectedDucked: 0.2))
  // The user raised volume mid-dictation: their new choice must not be clobbered.
  #expect(!MediaDuckingCalculator.shouldRestore(current: 0.5, expectedDucked: 0.2))
  #expect(!MediaDuckingCalculator.shouldRestore(current: 0.1, expectedDucked: 0.2))
  #expect(!MediaDuckingCalculator.shouldRestore(current: .nan, expectedDucked: 0.2))
  #expect(!MediaDuckingCalculator.shouldRestore(current: 0.2, expectedDucked: .infinity))
}

// MARK: - Clamshell

@Test func clamshellWarnsOnlyForClosedLidBuiltinMicOutsideMeetings() {
  #expect(ClamshellPolicy.warning(lidClosed: true, isBuiltInMic: true)
    == "MacBook lid is closed — built-in microphone may sound muffled. Select an external microphone.")
  #expect(ClamshellPolicy.warning(lidClosed: false, isBuiltInMic: true) == nil)
  #expect(ClamshellPolicy.warning(lidClosed: true, isBuiltInMic: false) == nil)
  #expect(ClamshellPolicy.warning(lidClosed: false, isBuiltInMic: false) == nil)
  #expect(ClamshellPolicy.warning(lidClosed: true, isBuiltInMic: true, isMeeting: true) == nil)
}

// MARK: - Waveform

@Test func waveformZerosForEmptyShortAndSilentInput() {
  #expect(WaveformEnvelope.peaks(from: Data(), count: 4) == [0, 0, 0, 0])
  #expect(WaveformEnvelope.peaks(from: Data(), count: 0) == [])
  #expect(WaveformEnvelope.peaks(from: Data(), count: -2) == [])
  // A lone trailing byte is not a complete sample.
  #expect(WaveformEnvelope.peaks(from: Data([0x40]), count: 3) == [0, 0, 0])
  #expect(WaveformEnvelope.peaks(from: Data(repeating: 0, count: 16), count: 2) == [0, 0])
}

@Test func waveformLoudHalfPeaksHigherAndStaysInRange() throws {
  var samples = [Int16](repeating: 64, count: 400)
  samples += [Int16](repeating: 8192, count: 400)
  let peaks = WaveformEnvelope.peaks(from: pcmData(samples), count: 8)
  #expect(peaks.count == 8)
  #expect(peaks.allSatisfy { $0 >= 0 && $0 <= 1 })
  let quietPeak = peaks.prefix(4).max() ?? 0
  let loudPeak = peaks.suffix(4).max() ?? 0
  #expect(loudPeak > quietPeak)
  #expect(loudPeak == 1)
  // A full-scale negative sample reaches exactly 1.0 after normalization.
  let fullScale = WaveformEnvelope.peaks(from: pcmData([Int16.min, 0, Int16.min]), count: 3)
  #expect(fullScale.allSatisfy { $0 >= 0 && $0 <= 1 })
  #expect(fullScale[0] == 1)
}

@Test func waveformQuietSignalKeepsTrueSmallPeaks() {
  // A max peak at or below 0.05 skips soft normalization and keeps the true amplitude visible.
  let peaks = WaveformEnvelope.peaks(from: pcmData([Int16](repeating: 100, count: 8)), count: 4)
  #expect(peaks.allSatisfy { $0 >= 0 && $0 <= 1 })
  #expect(peaks[0] < 0.01)
}

// MARK: - HistoryExport

@Test func markdownHistoryHasStatsMetadataAndText() throws {
  let calendar = utcCalendar()
  let date = Date(timeIntervalSince1970: 1_764_900_000)
  let now = date.addingTimeInterval(3600)
  let take = Take(
    id: UUID(), date: date, text: "Hello world", hasAudio: false,
    durationSeconds: 12, routeName: "local", modelName: "whisper", presetName: "Notes"
  )
  let markdown = HistoryExport.markdown([take], now: now, calendar: calendar)
  #expect(markdown.hasPrefix("# Yapperly History"))
  let summary = DictationStats.compute(from: [take], now: now, calendar: calendar).summaryLine
  #expect(markdown.contains(summary))
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime]
  #expect(markdown.contains("## \(formatter.string(from: date))"))
  #expect(markdown.contains("2 words"))
  #expect(markdown.contains("12s"))
  #expect(markdown.contains("local"))
  #expect(markdown.contains("whisper"))
  #expect(markdown.contains("Notes"))
  #expect(markdown.contains("Hello world"))
  // Empty history still renders the title and an honest summary.
  let empty = HistoryExport.markdown([], now: now, calendar: calendar)
  #expect(empty.hasPrefix("# Yapperly History"))
  #expect(empty.contains("No saved dictations yet"))
}

@Test func jsonlHistoryRoundTripsTakesDeterministically() throws {
  let date = Date(timeIntervalSince1970: 1_764_900_000)
  let takes = [
    Take(id: UUID(), date: date, text: "First take", hasAudio: true, durationSeconds: 9,
         routeName: "cloud", modelName: "gpt", presetName: "Email"),
    Take(id: UUID(), date: date.addingTimeInterval(60), text: "Second", hasAudio: false),
  ]
  let jsonl = try HistoryExport.jsonl(takes)
  let lines = jsonl.components(separatedBy: "\n")
  #expect(lines.count == 2)
  // Sorted keys put the date first; ISO-8601 keeps it readable and decodable.
  #expect(lines[0].hasPrefix("{\"date\":\""))
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime]
  #expect(lines[0].contains(formatter.string(from: date)))
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  let decoded = try lines.map { try decoder.decode(Take.self, from: Data($0.utf8)) }
  #expect(decoded == takes)
  // Deterministic output: the same input always produces the same bytes.
  #expect(try HistoryExport.jsonl(takes) == jsonl)
}

// MARK: - WritingAgent privacy

@Test func defaultAgentHidesHistoryAndKeepsRewriting() throws {
  var settings = StudioStyle()
  settings.rules = "air pods = AirPods"
  let agent = WritingAgent(style: settings)

  let listed = try jsonRPC(agent.reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
  #expect(toolNames(listed) == ["apply_replacements"])

  for tool in ["search_history", "get_stats"] {
    let call = try jsonRPC(agent.reply(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"\(tool)\",\"arguments\":{}}}"
    ))
    #expect(errorCode(call) == -32602)
    #expect(errorMessage(call) == "Expected apply_replacements and at most 64 KiB of text")
  }

  // Explicitly allowing history without handing over a store stays private too.
  let noStore = WritingAgent(style: settings, allowHistory: true)
  let noStoreListed = try jsonRPC(noStore.reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
  #expect(toolNames(noStoreListed) == ["apply_replacements"])

  // Pre-existing behavior is untouched.
  let applied = try jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"apply_replacements","arguments":{"text":"air pods"}}}"#
  ))
  #expect(try contentText(applied).contains("AirPods"))
  let initialized = try jsonRPC(agent.reply(#"{"jsonrpc":"2.0","id":4,"method":"initialize"}"#))
  #expect((initialized["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
  let ping = try jsonRPC(agent.reply(#"{"jsonrpc":"2.0","id":5,"method":"ping"}"#))
  #expect(ping["result"] != nil)
}

@Test(.enabled(if: protectedFilesWritable))
func optInAgentListsAllToolsWithStrictSchemas() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = TakeStore(folder: directory)
  try store.save("Buy AirPods pro", audio: Data(), mode: .text, routeName: "local",
                 modelName: "whisper", presetName: "Notes")
  let agent = WritingAgent(style: StudioStyle(), takeStore: store, allowHistory: true)
  let listed = try jsonRPC(agent.reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
  #expect(toolNames(listed) == ["apply_replacements", "search_history", "get_stats"])
  let tools = try #require((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
  let search = try #require(tools.first { $0["name"] as? String == "search_history" })
  let searchSchema = try #require(search["inputSchema"] as? [String: Any])
  #expect(searchSchema["additionalProperties"] as? Bool == false)
  let searchProps = try #require(searchSchema["properties"] as? [String: Any])
  #expect((searchProps["query"] as? [String: Any])?["type"] as? String == "string")
  #expect((searchProps["limit"] as? [String: Any])?["type"] as? String == "integer")
  let stats = try #require(tools.first { $0["name"] as? String == "get_stats" })
  let statsSchema = try #require(stats["inputSchema"] as? [String: Any])
  #expect(statsSchema["additionalProperties"] as? Bool == false)
  #expect((statsSchema["properties"] as? [String: Any])?.isEmpty == true)
}

@Test(.enabled(if: protectedFilesWritable))
func optInSearchFiltersByQueryAndClampsLimit() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = TakeStore(folder: directory, limit: 30)
  try store.save("Buy AirPods pro", audio: Data(), mode: .text, routeName: "local",
                 modelName: "whisper", presetName: "Notes")
  try store.save("Ship the quarterly report", audio: Data(), mode: .text, routeName: "cloud")
  try store.save("air pods in the car", audio: Data(), mode: .text)
  for index in 0..<21 {
    try store.save("bulk item \(index)", audio: Data(), mode: .text)
  }
  let agent = WritingAgent(style: StudioStyle(), takeStore: store, allowHistory: true)
  func call(_ arguments: String) throws -> [[String: Any]] {
    let line = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_history","arguments":\#(arguments)}}"#
    return try searchResults(jsonRPC(agent.reply(line)))
  }
  // Case-insensitive matching across text, route, model, and preset.
  #expect(try call(#"{"query":"AIR"}"#).count == 2)
  #expect(try call(#"{"query":"cloud"}"#).count == 1)
  #expect(try call(#"{"query":"Whisper"}"#).count == 1)
  #expect(try call(#"{"query":"notes"}"#).count == 1)
  #expect(try call(#"{"query":"zzz-no-match"}"#).isEmpty)
  // Default limit is 10; out-of-range limits clamp to 1...20.
  #expect(try call("{}").count == 10)
  #expect(try call(#"{"limit":0}"#).count == 1)
  #expect(try call(#"{"limit":99}"#).count == 20)
  #expect(try call(#"{"limit":3}"#).count == 3)
  let boolLimit = try jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"search_history","arguments":{"limit":true}}}"#
  ))
  #expect(errorCode(boolLimit) == -32602)
  // Queries longer than 256 characters are rejected.
  let long = try jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"search_history","arguments":{"query":"\#(String(repeating: "x", count: 257))"}}}"#
  ))
  #expect(errorCode(long) == -32602)
  // Only the documented metadata fields appear; never audio bytes or file paths.
  let entries = try call(#"{"query":"air"}"#)
  let expectedKeys: Set = ["id", "date", "text", "wordCount", "durationSeconds",
                           "routeName", "modelName", "presetName"]
  for entry in entries {
    #expect(Set(entry.keys) == expectedKeys)
    #expect(entry["text"] as? String != nil)
  }
  let raw = try contentText(jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_history","arguments":{"query":"air"}}}"#
  )))
  #expect(!raw.contains(".pcm"))
  #expect(!raw.contains(directory.path))
}

@Test(.enabled(if: protectedFilesWritable))
func optInStatsReturnNumbersWithoutTranscriptText() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = TakeStore(folder: directory)
  try store.save("zebra crossing notes", audio: Data(), mode: .text, durationSeconds: 30)
  try store.save("quantum flip flop", audio: Data(), mode: .text, durationSeconds: 30)
  let agent = WritingAgent(style: StudioStyle(), takeStore: store, allowHistory: true)
  let response = try jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_stats"}}"#
  ))
  let stats = try objectJSON(try contentText(response))
  #expect(stats["totalTakes"] as? Int == 2)
  #expect(stats["totalWords"] as? Int == 6)
  #expect(stats["totalSpeakingSeconds"] as? Int == 60)
  #expect(stats["averageWPM"] as? Int == 6)
  #expect(stats["estimatedMinutesSaved"] as? Double != nil)
  #expect(stats["currentStreakDays"] as? Int != nil)
  #expect(stats["summaryLine"] as? String != nil)
  // Numeric summary only: zero transcript leakage.
  #expect(!stats.keys.contains("text"))
  let raw = try contentText(response)
  #expect(!raw.contains("zebra"))
  #expect(!raw.contains("quantum"))
  #expect(!raw.contains("crossing"))
  // get_stats takes no arguments.
  let bad = try jsonRPC(agent.reply(
    #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_stats","arguments":{"text":"hi"}}}"#
  ))
  #expect(errorCode(bad) == -32602)
}
