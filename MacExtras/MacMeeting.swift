import AVFoundation
import AppKit
import CoreMedia
import ScreenCaptureKit
import YapperCore

/// Captures system audio and microphone audio into a temporary audio-only file.
/// The screen stream has no video output, so no screen frames are written to disk.
@MainActor
final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate {
  var onMicrophoneEnd: (@MainActor @Sendable () -> Void)?
  private(set) var isRecording = false {
    didSet {
      if oldValue && !isRecording { onMicrophoneEnd?() }
      onChange?()
    }
  }
  private(set) var failure: String? { didSet { onChange?() } }
  var onChange: (@MainActor () -> Void)?

  nonisolated private let audio = MeetingAudioWriter()
  private var stream: SCStream?
  private let sampleQueue = DispatchQueue(label: "app.yapperly.meeting-audio")
  private(set) var fileURL: URL?

  func start() async throws {
    guard !isRecording, stream == nil else { throw Problem("Meeting capture is already running.") }
    guard #available(macOS 15.0, *) else {
      throw Problem("Meeting capture needs macOS 15 or later.")
    }
    failure = nil
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
    } catch {
      throw Problem(
        "Allow Screen Recording in System Settings, then try again. \(error.localizedDescription)")
    }
    guard let display = content.displays.first else {
      throw Problem("No display is available for system audio capture.")
    }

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
      throw Problem(
        "Could not start meeting capture. Check Screen Recording and Microphone access. \(error.localizedDescription)"
      )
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

@MainActor
final class MeetingSheetController: NSWindowController {
  private let capture = MeetingCapture()
  private let providerName: String
  private let polishEnabled: Bool
  private let requestMicrophone: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
  private let onImportPCM: @Sendable (Data) -> Void

  private weak var hostWindow: NSWindow?
  private var onDismiss: (() -> Void)?
  private var working = false { didSet { refresh() } }
  private var errorMessage = "" { didSet { refresh() } }
  private var startTime = Date()
  private var timerTask: Task<Void, Never>?

  private let failureLabel = NSTextField(wrappingLabelWithString: "")
  private let errorLabel = NSTextField(wrappingLabelWithString: "")
  private let recordingLabel = NSTextField(labelWithString: "")
  private let spinner = NSProgressIndicator()
  private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
  private let actionButton = NSButton(title: "Start meeting capture", target: nil, action: nil)

  init(
    providerName: String,
    polishEnabled: Bool,
    requestMicrophone: @escaping @Sendable (@escaping @Sendable (Bool) -> Void) -> Void,
    onMicrophoneEnd: @escaping @MainActor @Sendable () -> Void,
    onImportPCM: @escaping @Sendable (Data) -> Void
  ) {
    self.providerName = providerName
    self.polishEnabled = polishEnabled
    self.requestMicrophone = requestMicrophone
    capture.onMicrophoneEnd = onMicrophoneEnd
    self.onImportPCM = onImportPCM
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 490, height: 300),
      styleMask: [.titled],
      backing: .buffered,
      defer: false)
    sheet.colorSpace = .sRGB
    sheet.isReleasedWhenClosed = false
    super.init(window: sheet)
    buildUI()
    capture.onChange = { [weak self] in self?.refresh() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
    guard let sheet = window else { return }
    hostWindow = parent
    self.onDismiss = onDismiss
    refresh()
    parent.beginSheet(sheet) { [weak self] _ in
      guard let self else { return }
      self.timerTask?.cancel()
      self.timerTask = nil
      Task { await self.capture.cancel() }
      self.onDismiss?()
      self.onDismiss = nil
    }
  }

  private func closeSheet() {
    guard let sheet = window else { return }
    hostWindow?.endSheet(sheet)
  }

  private func buildUI() {
    guard let content = window?.contentView else { return }
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
    ])

    let title = NSTextField(labelWithString: "Record a meeting")
    title.font = .systemFont(ofSize: 20, weight: .bold)
    stack.addArrangedSubview(title)

    let intro = NSTextField(
      wrappingLabelWithString:
        "Get everyone’s permission first. This records your microphone and other apps’ audio, including notifications. No screen video is saved."
    )
    intro.font = .systemFont(ofSize: 13)
    stack.addArrangedSubview(intro)

    let providerDetail = NSTextField(
      wrappingLabelWithString:
        "When you finish, the audio is transcribed with \(providerName). "
        + (polishEnabled ? "Cleanup also sends text to your text provider." : "")
    )
    providerDetail.font = .systemFont(ofSize: 13)
    stack.addArrangedSubview(providerDetail)

    let retentionNote = NSTextField(
      wrappingLabelWithString:
        "The temporary file is removed after decoding. History follows your retention settings."
    )
    retentionNote.font = .systemFont(ofSize: 12)
    retentionNote.textColor = .secondaryLabelColor
    stack.addArrangedSubview(retentionNote)

    failureLabel.textColor = .systemRed
    failureLabel.font = .systemFont(ofSize: 12)
    stack.addArrangedSubview(failureLabel)

    errorLabel.textColor = .systemRed
    errorLabel.font = .systemFont(ofSize: 12)
    stack.addArrangedSubview(errorLabel)

    recordingLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    recordingLabel.textColor = .systemRed
    stack.addArrangedSubview(recordingLabel)

    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false

    cancelButton.target = self
    cancelButton.action = #selector(cancelTapped)

    actionButton.bezelStyle = .rounded
    actionButton.keyEquivalent = "\r"
    actionButton.target = self
    actionButton.action = #selector(actionTapped)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let buttons = NSStackView(views: [cancelButton, spacer, spinner, actionButton])
    buttons.orientation = .horizontal
    buttons.alignment = .centerY
    buttons.spacing = 10
    buttons.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(buttons)
    buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
  }

  private func refresh() {
    failureLabel.stringValue = capture.failure ?? ""
    failureLabel.isHidden = capture.failure == nil
    errorLabel.stringValue = errorMessage
    errorLabel.isHidden = errorMessage.isEmpty
    recordingLabel.isHidden = !capture.isRecording
    if capture.isRecording {
      let elapsed = max(0, Int(Date().timeIntervalSince(startTime)))
      recordingLabel.stringValue = String(
        format: "● Recording  %02d:%02d", elapsed / 60, elapsed % 60)
    }
    cancelButton.title = capture.isRecording ? "Discard" : "Cancel"
    actionButton.title =
      capture.isRecording ? "Finish and transcribe" : "Start meeting capture"
    cancelButton.isEnabled = !working
    actionButton.isEnabled = !working
    if working { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
  }

  private func startTimer() {
    timerTask?.cancel()
    timerTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(500))
        guard let self, self.capture.isRecording else { return }
        self.refresh()
      }
    }
  }

  @objc private func cancelTapped() {
    working = true
    Task {
      await capture.cancel()
      closeSheet()
    }
  }

  @objc private func actionTapped() {
    working = true
    errorMessage = ""
    Task {
      defer { working = false }
      do {
        if capture.isRecording {
          let url = try await capture.stop()
          defer { try? FileManager.default.removeItem(at: url) }
          let pcm = try await MacLocalSpeech.decodeMedia(fileAt: url)
          onImportPCM(pcm)
          closeSheet()
        } else {
          let allowed = await withCheckedContinuation { continuation in
            requestMicrophone { ok in continuation.resume(returning: ok) }
          }
          guard allowed else {
            throw Problem("Allow microphone access in System Settings.")
          }
          try await capture.start()
          startTime = Date()
          startTimer()
          refresh()
        }
      } catch {
        capture.onMicrophoneEnd?()
        errorMessage = error.localizedDescription
      }
    }
  }
}
