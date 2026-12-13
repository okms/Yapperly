import Foundation

public struct Frame: Sendable {
  public let pcm: Data
  public let level: Float

  public init(pcm: Data, level: Float) {
    self.pcm = pcm
    self.level = level
  }
}

#if canImport(AVFoundation)
@preconcurrency import AVFoundation

// Each instance belongs to one serial AVAudioEngine tap.
public final class Resampler: @unchecked Sendable {
  private let target: AVAudioFormat
  private let converter: AVAudioConverter
  private var outputBuffer: AVAudioPCMBuffer?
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
    let size = AVAudioFrameCount(
      max(1, ceil(Double(source.frameLength) * 16000 / source.format.sampleRate)))
    let output: AVAudioPCMBuffer
    if let cached = outputBuffer, cached.frameCapacity >= size {
      cached.frameLength = 0
      output = cached
    } else {
      guard let fresh = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: max(size, 1024)) else {
        throw Problem("Audio buffer unavailable.")
      }
      outputBuffer = fresh
      output = fresh
    }
    var error: NSError?
    var supplied = false
    let status = converter.convert(to: output, error: &error) { _, state in
      if supplied {
        state.pointee = .noDataNow
        return nil
      }
      supplied = true
      state.pointee = .haveData
      return source
    }
    guard status != .error, let samples = output.int16ChannelData?[0] else {
      throw Problem("Could not convert microphone audio.")
    }
    let count = Int(output.frameLength)
    let pcm = Data(bytes: samples, count: count * 2)
    let level = MicrophoneHistory.rms(samples: UnsafeBufferPointer(start: samples, count: count))
    return Frame(pcm: pcm, level: level)
  }
}
#endif
