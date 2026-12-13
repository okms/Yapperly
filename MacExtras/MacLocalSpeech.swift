import AVFoundation
import CoreMedia
import Foundation
import Speech
import YapperCore

/// Apple Speech and AVAssetReader media decoding, kept inside `YapperlyMacExtras.bundle` so
/// Speech.framework and AVAssetReader are never loaded at launch.
enum MacLocalSpeech {
  static var isAuthorized: Bool {
    SFSpeechRecognizer.authorizationStatus() == .authorized
  }

  static func requestAuthorization() async {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
    }
  }

  static func preflight(language: String = "") async throws {
    let status = await authorizationStatus()
    guard status == .authorized else {
      throw Problem(
        status == .denied || status == .restricted
          ? "Allow Speech Recognition in System Settings to use on-device dictation."
          : "Speech Recognition permission is required for on-device dictation.")
    }
    guard let recognizer = makeRecognizer(language: language),
      recognizer.isAvailable, recognizer.supportsOnDeviceRecognition
    else { throw Problem("On-device speech recognition is unavailable for this language.") }
  }

  static func transcribe(
    _ pcm: Data, language: String = "", terms: [String] = []
  ) async throws -> String {
    try await preflight(language: language)
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2),
      let recognizer = makeRecognizer(language: language), recognizer.isAvailable,
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
    else { throw Problem("On-device speech could not read this recording.") }
    let frames = pcm.count / 2
    guard frames <= Int(AVAudioFrameCount.max),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
      let destination = buffer.int16ChannelData?[0]
    else { throw Problem("The recording is too large for on-device speech recognition.") }
    pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: destination, count: pcm.count))
    buffer.frameLength = AVAudioFrameCount(frames)

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    // Always include the built-in app vocabulary, even for file and nearby transcription.
    request.contextualStrings = CursorContext.speechKeyterms(for: nil, extra: terms, limit: 100)
    request.append(buffer)
    request.endAudio()
    let duration = Double(frames) / 16_000
    let timeout = Duration.seconds(min(7_200, max(120, duration * 3 + 60)))
    return try await recognize(recognizer, request: request, timeout: timeout)
  }

  nonisolated private static func pcmSettings() -> [String: Any] {
    [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 16_000,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
  }

  /// Streams a file's audio to disk as mono, 16 kHz, signed 16-bit PCM. Memory use stays flat,
  /// so a meeting of any length can be decoded. An interrupted fragmented recording is read up
  /// to its last complete fragment.
  nonisolated static func decodeMedia(fileAt url: URL, toPCMFile destination: URL) async throws {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard !tracks.isEmpty else { throw Problem("This file has no audio track.") }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcmSettings())
    guard reader.canAdd(output) else { throw Problem("This file’s audio format is unsupported.") }
    reader.add(output)
    guard reader.startReading() else {
      throw Problem(reader.error?.localizedDescription ?? "Could not read this media file.")
    }
    try? FileManager.default.removeItem(at: destination)
    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
      throw Problem("Could not create the decoded audio file.")
    }
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    var chunk = Data()
    while let sample = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
      let count = CMBlockBufferGetDataLength(block)
      guard count > 0 else { continue }
      chunk.count = count
      let status = chunk.withUnsafeMutableBytes { bytes in
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: count, destination: bytes.baseAddress!)
      }
      guard status == noErr else {
        reader.cancelReading()
        throw Problem("Could not decode the media audio.")
      }
      try handle.write(contentsOf: chunk)
    }
    guard reader.status == .completed else {
      throw Problem(reader.error?.localizedDescription ?? "The media file could not be read.")
    }
  }

  /// Extracts audio from an audio or video file as mono, 16 kHz, signed 16-bit PCM.
  static func decodeMedia(fileAt url: URL) async throws -> Data {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard !tracks.isEmpty else {
      throw Problem("This file has no audio track.")
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ])
    guard reader.canAdd(output) else { throw Problem("This file’s audio format is unsupported.") }
    reader.add(output)
    guard reader.startReading() else {
      throw Problem(reader.error?.localizedDescription ?? "Could not read this media file.")
    }
    var pcm = Data()
    while let sample = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
      let count = CMBlockBufferGetDataLength(block)
      guard count > 0 else { continue }
      guard pcm.count <= 230_400_000 - count else {
        reader.cancelReading()
        throw Problem("Media files longer than two hours are not supported.")
      }
      let offset = pcm.count
      pcm.count += count
      let status = pcm.withUnsafeMutableBytes { bytes in
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: count,
          destination: bytes.baseAddress!.advanced(by: offset))
      }
      guard status == noErr else {
        reader.cancelReading()
        throw Problem("Could not decode the media audio.")
      }
    }
    guard reader.status == .completed, !pcm.isEmpty else {
      throw Problem(reader.error?.localizedDescription ?? "The media file contains no readable audio.")
    }
    return pcm
  }

  private static func makeRecognizer(language: String) -> SFSpeechRecognizer? {
    let tag = language.trimmingCharacters(in: .whitespacesAndNewlines)
    return SFSpeechRecognizer(
      locale: Locale(identifier: tag.isEmpty ? Locale.current.identifier : tag))
  }

  private static func authorizationStatus() async -> SFSpeechRecognizerAuthorizationStatus {
    let current = SFSpeechRecognizer.authorizationStatus()
    guard current == .notDetermined else { return current }
    return await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
  }

  private static func recognize(
    _ recognizer: SFSpeechRecognizer, request: SFSpeechRecognitionRequest,
    timeout: Duration
  ) async throws -> String {
    let gate = SpeechResultGate()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        gate.install(continuation)
        let task = recognizer.recognitionTask(with: request) { result, error in
          if let error {
            gate.finish(
              with: .failure(
                Problem("On-device recognition failed. \(error.localizedDescription)")))
          } else if let result, result.isFinal {
            let text = result.bestTranscription.formattedString
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
              gate.finish(with: .failure(Problem("No speech was recognized.", reason: .noSpeech)))
              return
            }
            gate.finish(with: .success(text))
          }
        }
        gate.install(task)
        gate.installTimeout(
          Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            gate.finish(with: .failure(Problem("On-device recognition timed out.")))
          })
      }
    } onCancel: {
      gate.finish(with: .failure(CancellationError()))
    }
  }
}

private final class SpeechResultGate: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = false
  private var continuation: CheckedContinuation<String, Error>?
  private var recognitionTask: SFSpeechRecognitionTask?
  private var timeoutTask: Task<Void, Never>?

  func install(_ value: CheckedContinuation<String, Error>) {
    lock.lock()
    let alreadyCompleted = completed
    if !alreadyCompleted { continuation = value }
    lock.unlock()
    if alreadyCompleted { value.resume(throwing: CancellationError()) }
  }

  func install(_ task: SFSpeechRecognitionTask) {
    lock.lock()
    let alreadyCompleted = completed
    if !alreadyCompleted { recognitionTask = task }
    lock.unlock()
    if alreadyCompleted { task.cancel() }
  }

  func installTimeout(_ task: Task<Void, Never>) {
    lock.lock()
    let alreadyCompleted = completed
    if !alreadyCompleted { timeoutTask = task }
    lock.unlock()
    if alreadyCompleted { task.cancel() }
  }

  func finish(with result: Result<String, Error>) {
    lock.lock()
    guard !completed else {
      lock.unlock()
      return
    }
    completed = true
    let continuation = continuation
    let recognitionTask = recognitionTask
    let timeoutTask = timeoutTask
    self.continuation = nil
    self.recognitionTask = nil
    self.timeoutTask = nil
    lock.unlock()
    timeoutTask?.cancel()
    recognitionTask?.cancel()
    continuation?.resume(with: result)
  }
}
