import AVFoundation
import AppKit
import Darwin
import Foundation
import YapperCore

@MainActor
@objc(YapperlyMacExtrasPluginImpl)
final class MacExtrasPluginImpl: NSObject, YapperlyMacExtrasPlugin {
  private var player: AVAudioPlayer?
  private var meetingCapture: MeetingCapture?
  private var activeNearby: NearbySheetController?

  override init() {
    super.init()
  }

  nonisolated private static func encodeError(_ error: Error) -> NSError {
    if let problem = error as? Problem {
      let code: Int =
        switch problem.reason {
        case .noSpeech: MacExtrasErrorDomain.codeNoSpeech
        case .finalTimeout: MacExtrasErrorDomain.codeFinalTimeout
        case .other, .rateLimited, .quotaExhausted: MacExtrasErrorDomain.codeOther
        }
      return NSError(
        domain: MacExtrasErrorDomain.problem,
        code: code,
        userInfo: [NSLocalizedDescriptionKey: problem.localizedDescription])
    }
    return error as NSError
  }

  func microphoneAuthorizationStatus() -> Int {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined: 0
    case .authorized: 1
    case .denied: 2
    case .restricted: 3
    @unknown default: 3
    }
  }

  func requestMicrophoneAccess(_ completion: @escaping @Sendable (Bool) -> Void) {
    Task {
      let granted = await AVCaptureDevice.requestAccess(for: .audio)
      completion(granted)
    }
  }

  func playAudio(wavData: Data) throws {
    stopAudio()
    let audioPlayer = try AVAudioPlayer(data: wavData)
    guard audioPlayer.play() else {
      throw Self.encodeError(Problem("Audio playback unavailable."))
    }
    player = audioPlayer
  }

  func stopAudio() {
    player?.stop()
    player = nil
  }

  func speechAuthorized() -> Bool {
    MacLocalSpeech.isAuthorized
  }

  func requestSpeechAuthorization(_ completion: @escaping @Sendable () -> Void) {
    Task {
      await MacLocalSpeech.requestAuthorization()
      completion()
    }
  }

  func preflightSpeech(language: String, completion: @escaping @Sendable (NSError?) -> Void) {
    Task {
      do {
        try await MacLocalSpeech.preflight(language: language)
        completion(nil)
      } catch {
        completion(Self.encodeError(error))
      }
    }
  }

  func transcribeSpeech(
    pcmData: Data,
    language: String,
    terms: [String],
    completion: @escaping @Sendable (String?, NSError?) -> Void
  ) {
    Task {
      do {
        let text = try await MacLocalSpeech.transcribe(pcmData, language: language, terms: terms)
        completion(text, nil)
      } catch {
        completion(nil, Self.encodeError(error))
      }
    }
  }

  nonisolated private static func catalogModel(_ id: String) throws -> LocalModel {
    guard let model = LocalModels.model(id) else {
      throw Problem("Choose an on-device speech model.")
    }
    return model
  }

  func prepareModel(
    _ model: String, directory: URL, completion: @escaping @Sendable (NSError?) -> Void
  ) {
    Task.detached(priority: .userInitiated) {
      do {
        try await ModelSpeech.shared.prepare(try Self.catalogModel(model), directory: directory)
        completion(nil)
      } catch {
        completion(Self.encodeError(error))
      }
    }
  }

  func transcribeModel(
    pcmData: Data,
    model: String,
    directory: URL,
    language: String,
    completion: @escaping @Sendable (String?, NSError?) -> Void
  ) {
    Task.detached(priority: .userInitiated) {
      do {
        let text = try await ModelSpeech.shared.transcribe(
          pcmData, model: try Self.catalogModel(model), directory: directory, language: language)
        completion(text, nil)
      } catch {
        completion(nil, Self.encodeError(error))
      }
    }
  }

  func unloadModel(_ completion: @escaping @Sendable () -> Void) {
    Task.detached {
      await ModelSpeech.shared.unload()
      completion()
    }
  }

  func decodeMedia(fileURL: URL, completion: @escaping @Sendable (Data?, NSError?) -> Void) {
    Task {
      do {
        let data = try await MacLocalSpeech.decodeMedia(fileAt: fileURL)
        completion(data, nil)
      } catch {
        completion(nil, Self.encodeError(error))
      }
    }
  }

  func decodeMedia(
    fileURL: URL, toPCMFile outputURL: URL, completion: @escaping @Sendable (NSError?) -> Void
  ) {
    Task.detached(priority: .userInitiated) {
      do {
        try await MacLocalSpeech.decodeMedia(fileAt: fileURL, toPCMFile: outputURL)
        completion(nil)
      } catch {
        completion(Self.encodeError(error))
      }
    }
  }

  func startMeetingCapture(
    systemURL: URL,
    microphoneURL: URL,
    onLevel: @escaping @Sendable (Float, Float) -> Void,
    onMicrophoneChanged: @escaping @Sendable (String) -> Void,
    onInterrupted: @escaping @Sendable (String) -> Void,
    completion: @escaping @Sendable (String?, NSError?) -> Void
  ) {
    guard meetingCapture?.isRecording != true else {
      completion(nil, Self.encodeError(Problem("Meeting capture is already running.")))
      return
    }
    let capture = MeetingCapture(onLevel: onLevel)
    meetingCapture = capture
    Task {
      do {
        let deviceName = try await capture.start(
          system: systemURL, microphone: microphoneURL,
          onMicrophoneChanged: onMicrophoneChanged, onInterrupted: onInterrupted)
        completion(deviceName, nil)
      } catch {
        self.meetingCapture = nil
        completion(nil, Self.encodeError(error))
      }
    }
  }

  func stopMeetingCapture(completion: @escaping @Sendable () -> Void) {
    guard let capture = meetingCapture else {
      completion()
      return
    }
    Task {
      await capture.stop()
      self.meetingCapture = nil
      malloc_zone_pressure_relief(nil, 0)
      completion()
    }
  }

  func presentNearbySheet(
    on parentWindow: NSWindow,
    currentStyleJSON: @escaping @Sendable () -> Data?,
    isBusy: @escaping @Sendable () -> Bool,
    receivedAudioDisclosure: @escaping @Sendable () -> String,
    onAcceptStyleJSON: @escaping @Sendable (Data) -> String?,
    onAcceptPCM: @escaping @Sendable (Data) -> Void,
    onDismiss: @escaping @Sendable () -> Void
  ) {
    guard activeNearby == nil else { return }
    let controller = NearbySheetController(
      currentStyleJSON: currentStyleJSON,
      isBusy: isBusy,
      receivedAudioDisclosure: receivedAudioDisclosure,
      onAcceptStyleJSON: onAcceptStyleJSON,
      onAcceptPCM: onAcceptPCM
    )
    activeNearby = controller
    controller.present(on: parentWindow) { [weak self] in
      self?.activeNearby = nil
      onDismiss()
      malloc_zone_pressure_relief(nil, 0)
    }
  }
}
