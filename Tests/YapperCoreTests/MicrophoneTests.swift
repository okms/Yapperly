#if canImport(AVFoundation)
import AVFoundation
import Testing

@testable import YapperCore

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
