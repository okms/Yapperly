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
  private var outputBuffer: AVAudioPCMBuffer?
  private var pending: AVAudioPCMBuffer?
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
    let needed = AVAudioFrameCount(ceil(Double(source.frameLength) * 16000 / source.format.sampleRate))
    let output: AVAudioPCMBuffer
    if let existing = outputBuffer, existing.frameCapacity >= needed {
      existing.frameLength = 0
      output = existing
    } else {
      guard let created = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: max(needed, 1024)) else {
        throw Problem("Audio buffer unavailable.")
      }
      outputBuffer = created
      output = created
    }
    var error: NSError?
    pending = source
    let status = converter.convert(to: output, error: &error) { [self] _, state in
      guard let next = self.pending else {
        state.pointee = .noDataNow
        return nil
      }
      self.pending = nil
      state.pointee = .haveData
      return next
    }
    pending = nil
    guard status != .error, let samples = output.int16ChannelData?[0] else {
      throw Problem("Could not convert microphone audio.")
    }
    let count = Int(output.frameLength)
    let pcm = Data(bytes: samples, count: count * 2)
    let level = MicrophoneHistory.rms(UnsafeBufferPointer(start: samples, count: count))
    return Frame(pcm: pcm, level: level)
  }
}
#endif
