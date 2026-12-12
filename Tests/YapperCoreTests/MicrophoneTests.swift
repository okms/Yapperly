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

@Test func microphoneHistoryTracksPCMVolumeSilenceAndReset() {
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
}

@Test func microphoneHistoryUsesSignedLittleEndianEnergyAndIgnoresInvalidFrames() {
  var measured = MicrophoneHistory()
  var expected = MicrophoneHistory()
  measured.append(pcm: Data([0, 16, 0, 240]))
  expected.append(rms: 0.125)
  #expect(measured.bars == expected.bars)
  measured.append(pcm: Data([1]))
  measured.append(pcm: Data())
  measured.append(rms: .nan)
  #expect(measured.bars == expected.bars)
}
