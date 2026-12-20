#if os(macOS)
  import AppKit
  import Foundation
  import YapperCore

  /// Lazily loads `YapperlyMacExtras.bundle` from `Contents/PlugIns` on first use so
  /// ScreenCaptureKit, MultipeerConnectivity, Speech, and AVAssetReader stay off the launch path.
  @MainActor
  enum MacExtrasLoader {
    private static var loadedPlugin: (any YapperlyMacExtrasPlugin)?

    static var ifLoaded: (any YapperlyMacExtrasPlugin)? { loadedPlugin }

    static func load() throws -> any YapperlyMacExtrasPlugin {
      if let loadedPlugin { return loadedPlugin }
      guard
        let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("YapperlyMacExtras.bundle"),
        let bundle = Bundle(url: url)
      else {
        throw Problem("Yapperly extras bundle is missing.")
      }
      do {
        try bundle.loadAndReturnError()
      } catch {
        throw Problem("Could not load Yapperly extras: \(error.localizedDescription)")
      }
      guard let principal = bundle.principalClass as? NSObject.Type,
        let instance = principal.init() as? any YapperlyMacExtrasPlugin
      else {
        throw Problem("Yapperly extras bundle has an invalid entry point.")
      }
      loadedPlugin = instance
      return instance
    }

    nonisolated static func convertError(_ error: NSError) -> Error {
      if error.domain == MacExtrasErrorDomain.problem {
        let reason: Problem.Reason =
          switch error.code {
          case MacExtrasErrorDomain.codeNoSpeech: .noSpeech
          case MacExtrasErrorDomain.codeFinalTimeout: .finalTimeout
          default: .other
          }
        return Problem(error.localizedDescription, reason: reason)
      }
      return error
    }

    static func microphoneAuthorizationStatus() -> MicAccess {
      guard let plugin = try? load() else { return .unknown }
      switch plugin.microphoneAuthorizationStatus() {
      case 1: return .allowed
      case 2: return .denied
      case 3: return .restricted
      default: return .unknown
      }
    }

    static func requestMicrophoneAccess() async {
      guard let plugin = try? load() else { return }
      await withCheckedContinuation { continuation in
        plugin.requestMicrophoneAccess { _ in
          continuation.resume()
        }
      }
    }

    static func speechAuthorized() -> Bool {
      (try? load().speechAuthorized()) ?? false
    }

    static func requestSpeechAuthorization() async {
      guard let plugin = try? load() else { return }
      await withCheckedContinuation { continuation in
        plugin.requestSpeechAuthorization {
          continuation.resume()
        }
      }
    }

    static func preflightSpeech(language: String) async throws {
      let plugin = try load()
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        plugin.preflightSpeech(language: language) { error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else {
            continuation.resume()
          }
        }
      }
    }

    static func transcribeSpeech(_ pcm: Data, language: String, terms: [String]) async throws -> String {
      let plugin = try load()
      return try await withCheckedThrowingContinuation { continuation in
        plugin.transcribeSpeech(pcmData: pcm, language: language, terms: terms) { text, error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else if let text {
            continuation.resume(returning: text)
          } else {
            continuation.resume(throwing: Problem("On-device recognition returned no text."))
          }
        }
      }
    }

    static func prepareModel(_ model: LocalModel, directory: URL) async throws {
      let plugin = try load()
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        plugin.prepareModel(model.id, directory: directory) { error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else {
            continuation.resume()
          }
        }
      }
    }

    static func transcribeModel(
      _ pcm: Data, model: LocalModel, directory: URL, language: String
    ) async throws -> String {
      let plugin = try load()
      return try await withCheckedThrowingContinuation { continuation in
        plugin.transcribeModel(
          pcmData: pcm, model: model.id, directory: directory, language: language
        ) { text, error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else if let text {
            continuation.resume(returning: text)
          } else {
            continuation.resume(throwing: Problem("On-device recognition returned no text."))
          }
        }
      }
    }

    /// Frees the loaded model. Does nothing when the extras bundle was never loaded.
    static func unloadModel() async {
      guard let plugin = ifLoaded else { return }
      await withCheckedContinuation { continuation in
        plugin.unloadModel { continuation.resume() }
      }
    }

    static func decodeMedia(fileAt url: URL, toPCMFile destination: URL) async throws {
      let plugin = try load()
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        plugin.decodeMedia(fileURL: url, toPCMFile: destination) { error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else {
            continuation.resume()
          }
        }
      }
    }

    static func identifyVoices(
      _ pcm: Data, progress: @escaping @Sendable (Double) -> Void
    ) async -> Data? {
      guard let plugin = try? load() else { return nil }
      return await withCheckedContinuation { continuation in
        plugin.identifyVoices(pcm: pcm, progress: progress) { continuation.resume(returning: $0) }
      }
    }

    static func startMeetingCapture(
      system: URL, microphone: URL, onLevel: @escaping @Sendable (Float, Float) -> Void,
      onMicrophoneChanged: @escaping @Sendable (String) -> Void,
      onInterrupted: @escaping @Sendable (String) -> Void
    ) async throws -> String {
      let plugin = try load()
      return try await withCheckedThrowingContinuation { continuation in
        plugin.startMeetingCapture(
          systemURL: system, microphoneURL: microphone, onLevel: onLevel,
          onMicrophoneChanged: onMicrophoneChanged, onInterrupted: onInterrupted
        ) { name, error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else {
            continuation.resume(returning: name ?? "System microphone")
          }
        }
      }
    }

    static func stopMeetingCapture() async {
      guard let plugin = ifLoaded else { return }
      await withCheckedContinuation { continuation in
        plugin.stopMeetingCapture { continuation.resume() }
      }
    }

    static func decodeMedia(fileAt url: URL) async throws -> Data {
      let plugin = try load()
      return try await withCheckedThrowingContinuation { continuation in
        plugin.decodeMedia(fileURL: url) { data, error in
          if let error {
            continuation.resume(throwing: convertError(error))
          } else if let data {
            continuation.resume(returning: data)
          } else {
            continuation.resume(throwing: Problem("Could not decode the media audio."))
          }
        }
      }
    }
  }
#endif
