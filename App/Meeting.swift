#if os(macOS)
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import YapperCore

/// Captures system audio and microphone audio into a temporary audio-only file.
/// The screen stream has no video output, so no screen frames are written to disk.
@MainActor
final class MeetingCapture: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
  @Published private(set) var isRecording = false
  @Published private(set) var failure: String?

  nonisolated private let audio = MeetingAudioWriter()
  private var stream: SCStream?
  private let sampleQueue = DispatchQueue(label: "app.yapperly.meeting-audio")
  private(set) var fileURL: URL?

  func start() async throws {
    guard !isRecording, stream == nil else { throw Problem("Meeting capture is already running.") }
    guard #available(macOS 15.0, *) else { throw Problem("Meeting capture needs macOS 15 or later.") }
    failure = nil
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    } catch {
      throw Problem("Allow Screen Recording in System Settings, then try again. \(error.localizedDescription)")
    }
    guard let display = content.displays.first else { throw Problem("No display is available for system audio capture.") }

    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent("Yapperly-meeting-\(UUID().uuidString).mov")
    try audio.prepare(destination)
    fileURL = destination

    let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    let configuration = SCStreamConfiguration()
    configuration.width = 2
    configuration.height = 2
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    configuration.queueDepth = 1
    configuration.capturesAudio = true
    configuration.captureMicrophone = true
    configuration.sampleRate = 48_000
    configuration.channelCount = 2

    let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
    do {
      try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
      try capture.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
      try await capture.startCapture()
      stream = capture
      isRecording = true
    } catch {
      audio.cancel()
      try? FileManager.default.removeItem(at: destination)
      fileURL = nil
      throw Problem("Could not start meeting capture. Check Screen Recording and Microphone access. \(error.localizedDescription)")
    }
  }

  /// Stops both sources and returns the temporary audio file for transcription.
  func stop() async throws -> URL {
    guard let stream, let fileURL else { throw Problem("Meeting capture is not running.") }
    do {
      try await stream.stopCapture()
    } catch {
      audio.cancel()
      try? FileManager.default.removeItem(at: fileURL)
      self.stream = nil
      self.fileURL = nil
      isRecording = false
      throw Problem("Meeting audio could not be finalized. \(error.localizedDescription)")
    }
    self.stream = nil
    isRecording = false
    do {
      try await audio.finish()
      return fileURL
    } catch {
      try? FileManager.default.removeItem(at: fileURL)
      self.fileURL = nil
      throw error
    }
  }

  func cancel() async {
    if let stream { try? await stream.stopCapture() }
    stream = nil
    isRecording = false
    audio.cancel()
    if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    fileURL = nil
  }

  nonisolated func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    guard type == .audio || type == .microphone else { return }
    audio.append(sampleBuffer, from: type)
  }

  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    Task { @MainActor [weak self] in
      self?.captureFailed(error)
    }
  }

  private func captureFailed(_ error: Error) {
    failure = "Meeting capture stopped. \(error.localizedDescription)"
    isRecording = false
    stream = nil
    audio.cancel()
    if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    fileURL = nil
  }
}

/// AVAssetWriter accepts samples from both ScreenCaptureKit sources and stores two audio tracks.
/// No video writer input is configured.
private final class MeetingAudioWriter: @unchecked Sendable {
  private let lock = NSLock()
  private var writer: AVAssetWriter?
  private var systemAudio: AVAssetWriterInput?
  private var microphone: AVAssetWriterInput?
  private var startedSession = false
  private var appendFailure: Error?

  func prepare(_ url: URL) throws {
    lock.lock()
    defer { lock.unlock() }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 48_000,
      AVNumberOfChannelsKey: 2,
      AVEncoderBitRateKey: 128_000,
    ]
    let system = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
    let mic = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
    system.expectsMediaDataInRealTime = true
    mic.expectsMediaDataInRealTime = true
    guard writer.canAdd(system) else {
      throw Problem("The audio recorder could not prepare both meeting audio tracks.")
    }
    writer.add(system)
    guard writer.canAdd(mic) else {
      throw Problem("The audio container cannot store separate microphone and system tracks.")
    }
    writer.add(mic)
    guard writer.startWriting() else {
      throw writer.error ?? Problem("The audio recorder could not start writing.")
    }
    self.writer = writer
    systemAudio = system
    microphone = mic
    startedSession = false
    appendFailure = nil
  }

  func append(_ sample: CMSampleBuffer, from type: SCStreamOutputType) {
    guard CMSampleBufferDataIsReady(sample) else { return }
    lock.lock()
    defer { lock.unlock() }
    guard let writer, writer.status == .writing, appendFailure == nil else { return }
    if !startedSession {
      writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
      startedSession = true
    }
    let input = type == .microphone ? microphone : systemAudio
    guard let input, input.isReadyForMoreMediaData else { return }
    if !input.append(sample) {
      appendFailure = writer.error ?? Problem("Meeting audio could not be written.")
    }
  }

  func finish() async throws {
    let writer: AVAssetWriter = try withLock {
      guard let writer = self.writer else { throw Problem("Meeting audio writer is unavailable.") }
      guard startedSession else {
        writer.cancelWriting()
        self.writer = nil
        systemAudio = nil
        microphone = nil
        throw Problem("No meeting audio was captured. Check microphone and system audio access.")
      }
      systemAudio?.markAsFinished()
      microphone?.markAsFinished()
      if let appendFailure {
        writer.cancelWriting()
        self.writer = nil
        systemAudio = nil
        microphone = nil
        throw appendFailure
      }
      return writer
    }
    await withCheckedContinuation { continuation in
      writer.finishWriting { continuation.resume() }
    }
    guard writer.status == .completed else {
      throw writer.error ?? Problem("Meeting audio could not be finalized.")
    }
    withLock {
      self.writer = nil
      systemAudio = nil
      microphone = nil
    }
  }

  func cancel() {
    withLock {
      systemAudio?.markAsFinished()
      microphone?.markAsFinished()
      writer?.cancelWriting()
      writer = nil
      systemAudio = nil
      microphone = nil
      startedSession = false
      appendFailure = nil
    }
  }

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}
#endif
