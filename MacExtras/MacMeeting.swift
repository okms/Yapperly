import AVFoundation
import AppKit
import CoreMedia
import ScreenCaptureKit
import YapperCore

/// Captures system audio and microphone audio into two audio-only files.
/// The screen stream has no video output, so no screen frames are written to disk.
/// The files stay on disk when capture ends or fails. Only the app removes them.
@MainActor
final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate {
  private(set) var isRecording = false
  private var onInterrupted: (@Sendable (String) -> Void)?
  nonisolated let onLevel: @Sendable (Float, Float) -> Void

  init(onLevel: @escaping @Sendable (Float, Float) -> Void) {
    self.onLevel = onLevel
    super.init()
  }

  nonisolated private let systemAudio = MeetingTrackWriter()
  nonisolated private let microphone = MeetingTrackWriter()
  nonisolated(unsafe) private var systemLevel: Float = 0
  nonisolated(unsafe) private var microphoneLevel: Float = 0
  nonisolated(unsafe) private var lastLevelUpdate: TimeInterval = 0
  private var inputMonitor: Task<Void, Never>?
  private var stream: SCStream?
  private let sampleQueue = DispatchQueue(label: "app.yapperly.meeting-audio")

  func start(
    system: URL, microphone micURL: URL,
    onMicrophoneChanged: @escaping @Sendable (String) -> Void,
    onInterrupted: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    guard !isRecording, stream == nil else { throw Problem("Meeting capture is already running.") }
    guard #available(macOS 15.0, *) else {
      throw Problem("Meeting capture needs macOS 15 or later.")
    }
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
    } catch {
      throw Problem(
        "Allow Screen & System Audio Recording for Yapperly in System Settings, then try again. \(error.localizedDescription)"
      )
    }
    guard let display = content.displays.first else {
      throw Problem("No display is available for system audio capture.")
    }

    guard let device = AVCaptureDevice.default(for: .audio) else {
      throw Problem("No microphone is available. Check Sound settings and try again.")
    }
    try systemAudio.prepare(system)
    try microphone.prepare(micURL)

    let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    let configuration = Self.configuration(inputID: device.uniqueID)
    let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
    do {
      try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
      try capture.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
      try await capture.startCapture()
      stream = capture
      self.onInterrupted = onInterrupted
      isRecording = true
      followInput(on: capture, initialID: device.uniqueID, changed: onMicrophoneChanged)
      return device.localizedName
    } catch {
      systemAudio.discard()
      microphone.discard()
      throw Problem(
        "Could not start meeting capture. Check Screen & System Audio Recording and Microphone access. \(error.localizedDescription)"
      )
    }
  }

  @available(macOS 15.0, *)
  private static func configuration(inputID: String) -> SCStreamConfiguration {
    let configuration = SCStreamConfiguration()
    configuration.width = 2
    configuration.height = 2
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    configuration.queueDepth = 1
    configuration.capturesAudio = true
    configuration.excludesCurrentProcessAudio = true
    configuration.captureMicrophone = true
    configuration.microphoneCaptureDeviceID = inputID
    configuration.sampleRate = 48_000
    configuration.channelCount = 2

    return configuration
  }

  @available(macOS 15.0, *)
  private func followInput(
    on stream: SCStream, initialID: String, changed: @escaping @Sendable (String) -> Void
  ) {
    inputMonitor = Task {
      var activeID = initialID
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let device = AVCaptureDevice.default(for: .audio),
          device.uniqueID != activeID else { continue }
        do {
          try await stream.updateConfiguration(Self.configuration(inputID: device.uniqueID))
          guard !Task.isCancelled else { return }
          activeID = device.uniqueID
          changed(device.localizedName)
        } catch {
          // Keep the last accepted name and retry the current default on the next tick.
          continue
        }
      }
    }
  }

  /// Stops both sources and closes the files. Whatever was captured stays readable.
  func stop() async {
    inputMonitor?.cancel()
    inputMonitor = nil
    onInterrupted = nil
    if let stream { try? await stream.stopCapture() }
    stream = nil
    isRecording = false
    await systemAudio.finish()
    await microphone.finish()
  }

  nonisolated func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    if lastLevelUpdate == 0 {
      lastLevelUpdate = now
    } else if now - lastLevelUpdate >= 0.05 {
      onLevel(microphoneLevel, systemLevel)
      systemLevel = 0
      microphoneLevel = 0
      lastLevelUpdate = now
    }
    switch type {
    case .audio:
      if let level = systemAudio.append(sampleBuffer) { systemLevel = max(systemLevel, level) }
    case .microphone:
      if let level = microphone.append(sampleBuffer) { microphoneLevel = max(microphoneLevel, level) }
    default: break
    }
  }

  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    let message = error.localizedDescription
    Task { @MainActor [weak self] in
      guard let self, self.isRecording else { return }
      let report = self.onInterrupted
      await self.stop()
      report?("Meeting capture stopped early. \(message)")
    }
  }
}

/// Writes one track as a fragmented QuickTime file. Fragments reach the disk every few seconds, so
/// a crash or power loss costs only the last moments.
private final class MeetingTrackWriter: @unchecked Sendable {
  // Visit each PCM plane directly. ScreenCaptureKit can supply planar stereo system audio
  // and a microphone with a different channel count or sample representation.
  static func level(_ sample: CMSampleBuffer) -> Float {
    guard let description = sample.formatDescription,
      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
      format.mFormatID == kAudioFormatLinearPCM
    else { return 0 }
    let floating = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    let channels = planar ? 1 : max(1, Int(format.mChannelsPerFrame))
    let bytes = Int(format.mBytesPerFrame) / channels
    let pcm24 = !floating && format.mBitsPerChannel == 24
    guard (pcm24 && (3...4).contains(bytes)) || bytes == 4 || (!floating && bytes == 2)
    else { return 0 }
    return (try? sample.withAudioBufferList { buffers, _ -> Float in
      var sum = 0.0
      var count = 0
      for buffer in buffers {
        guard let data = buffer.mData else { continue }
        let samples = Int(buffer.mDataByteSize) / bytes
        if pcm24 {
          let bigEndian = format.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
          let high = format.mFormatFlags & kAudioFormatFlagIsAlignedHigh != 0
          let rms = MeetingAudio.rms24(
            UnsafeRawBufferPointer(start: data, count: Int(buffer.mDataByteSize)),
            stride: bytes, offset: high == bigEndian ? 0 : bytes - 3, bigEndian: bigEndian)
          sum += rms * rms * Double(samples)
          count += samples
          continue
        }
        for index in 0..<samples {
          let offset = index * bytes
          let value: Double
          if floating {
            value = Double(data.loadUnaligned(fromByteOffset: offset, as: Float.self))
          } else if bytes == 2 {
            value = Double(data.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32_768
          } else {
            value = Double(data.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2_147_483_648
          }
          sum += value * value
        }
        count += samples
      }
      return count == 0 ? 0 : Float(min(1, sqrt(sum / Double(count))))
    }) ?? 0
  }

  private let lock = NSLock()
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var url: URL?
  private var startedSession = false

  func prepare(_ url: URL) throws {
    lock.lock()
    defer { lock.unlock() }
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    let input = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: 128_000,
      ])
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else {
      throw Problem("The audio recorder could not prepare a meeting audio track.")
    }
    writer.add(input)
    guard writer.startWriting() else {
      throw writer.error ?? Problem("The audio recorder could not start writing.")
    }
    self.writer = writer
    self.input = input
    self.url = url
    startedSession = false
  }

  func append(_ sample: CMSampleBuffer) -> Float? {
    guard CMSampleBufferDataIsReady(sample), CMSampleBufferGetNumSamples(sample) > 0 else { return nil }
    lock.lock()
    defer { lock.unlock() }
    guard let writer, let input, writer.status == .writing else { return nil }
    if !startedSession {
      let first = CMSampleBufferGetPresentationTimeStamp(sample)
      guard first.isValid else { return nil }
      writer.startSession(atSourceTime: first)
      startedSession = true
      // Both tracks share the capture clock. The marker puts them on one timeline later.
      if let url {
        try? Data(String(first.seconds).utf8).write(
          to: url.appendingPathExtension("start"), options: .atomic)
      }
    }
    guard input.isReadyForMoreMediaData else { return nil }
    let level = Self.level(sample)
    guard input.append(sample) else { return nil }
    return level
  }

  func finish() async {
    let active: AVAssetWriter? = withLock {
      let current = writer
      input?.markAsFinished()
      writer = nil
      input = nil
      guard let current else { return nil }
      guard startedSession, current.status == .writing else {
        current.cancelWriting()
        return nil
      }
      return current
    }
    guard let active else { return }
    await withCheckedContinuation { continuation in
      active.finishWriting { continuation.resume() }
    }
  }

  func discard() {
    withLock {
      writer?.cancelWriting()
      writer = nil
      input = nil
      if let url {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("start"))
      }
      url = nil
      startedSession = false
    }
  }

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}
