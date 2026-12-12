import AVFoundation
import Foundation
import Speech
import CoreMedia
import YapperCore

/// Apple Speech configured to reject network recognition. Recording audio and imported files stay
/// on this device.
enum LocalSpeech {
  static func preflight(language: String = "") async throws {
    let status = await authorizationStatus()
    guard status == .authorized else {
      throw Problem(status == .denied || status == .restricted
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
    pcm.copyBytes(to: UnsafeMutableRawBufferPointer(
      start: destination, count: pcm.count))
    buffer.frameLength = AVAudioFrameCount(frames)

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    if !terms.isEmpty { request.contextualStrings = Array(terms.prefix(100)) }
    request.append(buffer)
    request.endAudio()
    return try await recognize(recognizer, request: request)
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

  static func transcribeMedia(
    fileAt url: URL, language: String = "", terms: [String] = []
  ) async throws -> String {
    try await transcribe(decodeMedia(fileAt: url), language: language, terms: terms)
  }

  static func transcribe(
    fileAt url: URL, language: String = "", terms: [String] = []
  ) async throws -> String {
    try await preflight(language: language)
    guard let recognizer = makeRecognizer(language: language), recognizer.isAvailable else {
      throw Problem("On-device speech recognition is unavailable for this language.")
    }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = true
    if !terms.isEmpty { request.contextualStrings = Array(terms.prefix(100)) }
    return try await recognize(recognizer, request: request)
  }

  private static func makeRecognizer(language: String) -> SFSpeechRecognizer? {
    let tag = language.trimmingCharacters(in: .whitespacesAndNewlines)
    return SFSpeechRecognizer(locale: Locale(identifier: tag.isEmpty ? Locale.current.identifier : tag))
  }

  private static func authorizationStatus() async -> SFSpeechRecognizerAuthorizationStatus {
    let current = SFSpeechRecognizer.authorizationStatus()
    guard current == .notDetermined else { return current }
    return await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
  }

  private static func recognize(
    _ recognizer: SFSpeechRecognizer, request: SFSpeechRecognitionRequest
  ) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      let gate = ResultGate()
      recognizer.recognitionTask(with: request) { result, error in
        if let error {
          gate.finish(continuation, with: .failure(Problem(
            "On-device recognition failed. \(error.localizedDescription)")))
        } else if let result, result.isFinal {
          let text = result.bestTranscription.formattedString
          guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            gate.finish(continuation, with: .failure(Problem("No speech was recognized.")))
            return
          }
          gate.finish(continuation, with: .success(text))
        }
      }
    }
  }
}

private final class ResultGate: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = false
  func finish(
    _ continuation: CheckedContinuation<String, Error>, with result: Result<String, Error>
  ) {
    lock.lock()
    defer { lock.unlock() }
    guard !completed else { return }
    completed = true
    continuation.resume(with: result)
  }
}
