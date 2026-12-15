import FluidAudio
import Foundation
import YapperCore

/// Read the same mapped PCM used for transcription, a window at a time. No extra copy of
/// the entire meeting, no conversion through a second decoder, and no voice enrollment.
private struct MeetingSamples: AudioSampleSource {
  let pcm: Data
  var sampleCount: Int { pcm.count / 2 }

  func copySamples(into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int) throws {
    guard offset >= 0, count > 0, offset < sampleCount else { return }
    pcm.withUnsafeBytes { bytes in
      for index in 0..<min(count, sampleCount - offset) {
        let value = bytes.loadUnaligned(fromByteOffset: (offset + index) * 2, as: Int16.self)
        destination[index] = Float(Int16(littleEndian: value)) / 32768
      }
    }
  }
}

extension MacExtrasPluginImpl {
  func identifyVoices(
    pcm: Data, progress: @escaping @Sendable (Double) -> Void,
    completion: @escaping @Sendable (Data?) -> Void
  ) {
    Task.detached(priority: .utility) {
      do {
        let manager = OfflineDiarizerManager()
        let result = try await manager.process(
          audioSource: MeetingSamples(pcm: pcm), audioLoadingSeconds: 0
        ) { done, total in
          if done == 1 || done == total || done.isMultiple(of: max(1, total / 100)) {
            progress(min(1, Double(done) / Double(max(1, total))))
          }
        }
        let segments = result.segments.map {
          MeetingVoice(id: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
        completion(try JSONEncoder().encode(segments))
      } catch {
        completion(nil)
      }
    }
  }
}
