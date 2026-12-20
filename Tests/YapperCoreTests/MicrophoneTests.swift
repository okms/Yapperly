import Foundation
import Testing
@testable import YapperCore

#if canImport(AVFoundation)
import AVFoundation

@Test func convertStereoToMono() throws {
  let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
  buffer.frameLength = 4800
  for channel in 0...1 {
    for n in 0..<4800 { buffer.floatChannelData![channel][n] = 0.25 }
  }
  let converter = try Resampler(format)
  // Initial conversion retains samples for filter lookahead. Check steady-state duration.
  let first = try converter.convert(buffer)
  #expect(!first.pcm.isEmpty)
  let frame = try converter.convert(buffer)
  #expect(frame.pcm.count == 3200)
  #expect(frame.level > 0.2 && frame.level < 0.3)
}
#endif

@Test func microphoneHistoryAndRMSAccuracy() {
  var history = MicrophoneHistory()
  let count = history.bars.count
  #expect(count > 0 && history.bars.allSatisfy { $0 == 0 })
  history.append(pcm: Data(repeating: 0, count: 2048))
  #expect(history.bars.allSatisfy { $0 == 0 })
  history.append(pcm: Data([0, 4, 0, 252]))
  let quiet = history.bars.last ?? 0
  #expect(quiet > 0)
  history.append(pcm: Data([0, 32, 0, 224]))
  #expect(history.bars.last ?? 0 > quiet)
  #expect(history.bars.dropLast().last == quiet)
  history.append(pcm: Data([0, 128, 255, 127]))
  #expect(history.bars.last == 1)
  for _ in 0..<count { history.append(rms: 0) }
  #expect(history.bars.count == count)
  #expect(history.bars.allSatisfy { $0 == 0 })
  history.append(rms: 0.25)
  history.reset()
  #expect(history.bars.allSatisfy { $0 == 0 })

  var measured = MicrophoneHistory()
  var expected = MicrophoneHistory()
  measured.append(pcm: Data([0, 16, 0, 240]))
  expected.append(rms: 0.125)
  #expect(measured.bars == expected.bars)
  measured.append(pcm: Data([1]))
  measured.append(pcm: Data())
  measured.append(rms: .nan)
  #expect(measured.bars == expected.bars)

  func scalarRMS(_ data: Data) -> Float {
    let n = data.count / 2
    guard n > 0 else { return 0 }
    var energy: Double = 0
    for i in stride(from: 0, to: n * 2, by: 2) {
      let lo = UInt16(data[data.startIndex + i])
      let hi = UInt16(data[data.startIndex + i + 1])
      let sample = Int16(bitPattern: lo | (hi << 8))
      let v = Double(sample) / 32768.0
      energy += v * v
    }
    return Float(sqrt(energy / Double(n)))
  }

  for byteCount in [0, 2, 4, 14, 16, 18, 30, 32, 2720] {
    var raw = Data(count: byteCount + 3)
    for i in 0..<raw.count { raw[i] = UInt8((i * 73 + 17) & 0xff) }
    // Aligned slice (offset 0) and odd-byte-unaligned slice (offset 1)
    for offset in [0, 1] {
      let slice = raw[offset..<(offset + byteCount)]
      let got = MicrophoneHistory.rms(slice)
      let want = scalarRMS(slice)
      #expect(abs(got - want) < 1e-5)
    }
  }

  let sampleArray: [Int16] = [Int16.min, -12345, -1, 0, 1, 12345, Int16.max, -500, 500, 1000]
  var pcm = Data(capacity: sampleArray.count * 2)
  for s in sampleArray {
    withUnsafeBytes(of: s.littleEndian) { pcm.append(contentsOf: $0) }
  }
  let ptrRMS = sampleArray.withUnsafeBufferPointer { MicrophoneHistory.rms(samples: $0) }
  #expect(abs(ptrRMS - scalarRMS(pcm)) < 1e-5)
}

@Test func pauseFilterRingBufferWraparoundAndPrecomputedRMS() {
  func makeQuietFrame(_ tag: UInt8, count: Int = 1000) -> Data {
    // Low-amplitude 16-bit LE samples: value = tag (<= 20), RMS <= 20/32768 < 0.002
    var data = Data(count: count)
    for i in stride(from: 0, to: count, by: 2) {
      data[i] = tag
      data[i + 1] = 0
    }
    return data
  }

  let loud = Data(repeating: 16, count: 1600)
  var standard = PauseFilter()
  var precomputed = PauseFilter()
  var frames: [Data] = []
  // 15 quiet frames of 1000 B = 15,000 B (> 2x ring capacity 6,400 B)
  for i in 1...15 {
    let frame = makeQuietFrame(UInt8(i), count: 1000)
    frames.append(frame)
    let rms = MicrophoneHistory.rms(frame)
    #expect(standard.consume(frame).isEmpty)
    #expect(precomputed.consume(frame, rms: rms).isEmpty)
  }

  let expectedPrefix = frames.reduce(into: Data()) { $0.append($1) }.suffix(6400)
  let burstStandard = standard.consume(loud)
  let burstPrecomputed = precomputed.consume(loud, rms: MicrophoneHistory.rms(loud))
  #expect(burstStandard == Data(expectedPrefix) + loud)
  #expect(burstPrecomputed == burstStandard)
}

@Test func keyboardWaveformMakesQuietSpeechVisible() {
  var history = MicrophoneHistory()
  for level: Float in [0, 0.0005, 0.002, 0.005, 0.01, 0.03, 0.1, 1] {
    history.append(rms: level, scale: .keyboard)
  }
  let bars = Array(history.bars.suffix(8))
  #expect(bars[0] == 0 && bars[1] == 0)
  #expect(bars[2] * 24 >= 8)
  #expect(bars[3] * 24 >= 16)
  #expect(bars[2] < bars[3] && bars[3] < bars[4] && bars[4] < bars[5])
  #expect(bars[5] < bars[6] && bars[6] < bars[7] && bars[7] <= 1)
}

@Test func waveformAdaptsToRecentSpeechLevelAcrossScales() {
  for scale: MicrophoneHistory.DisplayScale in [.standard, .keyboard] {
    var quiet = MicrophoneHistory()
    quiet.append(rms: 0, scale: scale)
    quiet.append(rms: 0.0005, scale: scale)
    #expect(quiet.bars.suffix(2).allSatisfy { $0 == 0 })

    // Quiet desk-distance iPad speech (0.002-0.0045 RMS) should reach clear amplitude.
    quiet.append(rms: 0.002, scale: scale)
    let soft = quiet.bars.last ?? 0
    quiet.append(rms: 0.0045, scale: scale)
    let peak = quiet.bars.last ?? 0
    #expect(soft >= 0.35)
    #expect(peak >= 0.8)

    // Relative scaling: after loud speech, background hum drops low and sustained quieter speech
    // gradually recovers amplitude as the recent peak decays.
    var adaptive = MicrophoneHistory()
    for _ in 0..<5 { adaptive.append(rms: 0.2, scale: scale) }
    adaptive.append(rms: 0.002, scale: scale)
    let humAfterLoud = adaptive.bars.last ?? 1
    #expect(humAfterLoud < 0.1)

    adaptive.append(rms: 0.008, scale: scale)
    let immediateQuiet = adaptive.bars.last ?? 0
    for _ in 0..<40 { adaptive.append(rms: 0.008, scale: scale) }
    let adaptedQuiet = adaptive.bars.last ?? 0
    #expect(adaptedQuiet > immediateQuiet * 2)
    #expect(adaptedQuiet >= 0.3)

    // Reset clears recent peak so the next take starts at full sensitivity.
    adaptive.reset()
    adaptive.append(rms: 0.0045, scale: scale)
    #expect((adaptive.bars.last ?? 0) >= 0.8)
  }
}

#if os(macOS)
@Test func meetingWaveformShowsQuietMicrophoneSignalAndBoundsLoudAudio() {
  var history = MicrophoneHistory()
  for level: Float in [0, 0.001, 0.003, 0.008, 0.02, 0.1, 0.8] {
    history.append(rms: level, scale: .meeting)
  }
  let bars = Array(history.bars.suffix(7))
  #expect(bars[0] == 0)
  #expect(bars[1] > 0)
  #expect(bars[1] < bars[2] && bars[2] < bars[3])
  #expect(bars[3] < bars[4] && bars[4] < bars[5])
  #expect(bars[5] < bars[6] && bars[6] <= 1)
}

#endif

@Test func meetingMeterReadsPacked24BitStereoAndPaddedMicrophones() {
  // Two signed 24-bit samples (+0.25, -0.25) in a 6-byte USB microphone frame.
  let stereo: [UInt8] = [0, 0, 0x20, 0, 0, 0xe0]
  for (bytes, stride, offset) in [
    (stereo, 3, 0),
    ([0, 0, 0x20, 0, 0, 0, 0xe0, 0xff], 4, 0),
    ([0, 0, 0, 0x20, 0, 0, 0, 0xe0], 4, 1),
  ] {
    let rms = bytes.withUnsafeBytes {
      MeetingAudio.rms24($0, stride: stride, offset: offset, bigEndian: false)
    }
    #expect(abs(rms - 0.25) < 0.00001)
  }
  let bigEndian = Array(stereo.reversed()).withUnsafeBytes {
    MeetingAudio.rms24($0, stride: 3, offset: 0, bigEndian: true)
  }
  #expect(abs(bigEndian - 0.25) < 0.00001)
  let silent = [UInt8](repeating: 0, count: 7).withUnsafeBytes {
    MeetingAudio.rms24($0, stride: 3, offset: 0, bigEndian: false)
  }
  #expect(silent == 0)
}

@Test func microphoneConsentWorksWithoutMacExtras() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let guide = try String(contentsOf: root.appendingPathComponent("App/AccessGuide.swift"), encoding: .utf8)
  #expect(guide.contains("AVCaptureDevice.authorizationStatus(for: .audio)"))
  #expect(guide.contains("AVCaptureDevice.requestAccess(for: .audio)"))
  #expect(!guide.contains("MacExtrasLoader.microphoneAuthorizationStatus"))
  #expect(!guide.contains("MacExtrasLoader.requestMicrophoneAccess"))
  let recorder = try String(contentsOf: root.appendingPathComponent("App/Recorder.swift"), encoding: .utf8)
  #expect(!recorder.contains("guard access == .allowed else { throw Problem(\"Allow microphone access in Settings.\") }"))
}
