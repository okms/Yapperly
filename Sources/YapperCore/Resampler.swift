#if canImport(AVFoundation)
@preconcurrency import AVFoundation

public struct Frame: Sendable {
  public let pcm: Data
  public let level: Float
}

// Each instance belongs to one serial AVAudioEngine tap.
public final class Resampler: @unchecked Sendable {
  private let target: AVAudioFormat
  private let converter: AVAudioConverter
  public init(_ source: AVAudioFormat) throws {
    guard source.sampleRate > 0, source.channelCount > 0,
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: source, to: format)
    else {
      throw Problem("Select an available microphone.")
    }
    self.converter = converter
    target = format
  }

  public func convert(_ source: AVAudioPCMBuffer) throws -> Frame {
    let size = ceil(Double(source.frameLength) * 16000 / source.format.sampleRate)
    guard
      let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(size))
    else { throw Problem("Audio buffer unavailable.") }
    var error: NSError?
    let input = SingleBuffer(source)
    let status = converter.convert(to: output, error: &error) { _, state in
      guard let next = input.take() else {
        state.pointee = .noDataNow
        return nil
      }
      state.pointee = .haveData
      return next
    }
    guard status != .error, let samples = output.int16ChannelData?[0] else {
      throw Problem("Could not convert microphone audio.")
    }
    let count = Int(output.frameLength)
    let sum = UnsafeBufferPointer(start: samples, count: count).reduce(Float(0)) { acc, value in
      let f = Float(value) / 32768
      return acc + f * f
    }
    return Frame(
      pcm: Data(bytes: samples, count: count * 2), level: sqrt(sum / Float(max(1, count))))
  }
}

// AVAudioConverter calls its input block synchronously, possibly more than once.
private final class SingleBuffer: @unchecked Sendable {
  private var buffer: AVAudioPCMBuffer?
  init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
  func take() -> AVAudioPCMBuffer? {
    defer { buffer = nil }
    return buffer
  }
}
#endif
