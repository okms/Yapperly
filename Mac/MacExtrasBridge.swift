#if os(macOS)
  import AppKit
  import Foundation

  /// ObjC bridge shared between `YapperlyMac` and the lazily loaded `YapperlyMacExtras.bundle`.
  @MainActor
  @objc(YapperlyMacExtrasPlugin)
  protocol YapperlyMacExtrasPlugin: NSObjectProtocol {
    // Microphone authorization (AVCaptureDevice — keeps AVFoundation out of YapperlyMac launch linkage)
    func microphoneAuthorizationStatus() -> Int
    func requestMicrophoneAccess(_ completion: @escaping @Sendable (Bool) -> Void)

    // History audio playback (AVAudioPlayer)
    func playAudio(wavData: Data) throws
    func stopAudio()

    // Apple Speech on-device recognition (Speech.framework)
    func speechAuthorized() -> Bool
    func requestSpeechAuthorization(_ completion: @escaping @Sendable () -> Void)
    func preflightSpeech(language: String, completion: @escaping @Sendable (NSError?) -> Void)
    func transcribeSpeech(
      pcmData: Data,
      language: String,
      terms: [String],
      completion: @escaping @Sendable (String?, NSError?) -> Void
    )

    // Downloaded speech models (FluidAudio + Core ML). `model` is a YapperCore catalog id,
    // `directory` holds that model's installed files and `language` is the dictation language.
    func prepareModel(
      _ model: String, directory: URL, completion: @escaping @Sendable (NSError?) -> Void)
    func transcribeModel(
      pcmData: Data,
      model: String,
      directory: URL,
      language: String,
      completion: @escaping @Sendable (String?, NSError?) -> Void
    )
    func unloadModel(_ completion: @escaping @Sendable () -> Void)

    // Media decoding (AVAssetReader / CoreMedia)
    func decodeMedia(fileURL: URL, completion: @escaping @Sendable (Data?, NSError?) -> Void)

    /// Streams one audio file to mono 16 kHz PCM on disk, however long it is.
    func decodeMedia(
      fileURL: URL, toPCMFile outputURL: URL, completion: @escaping @Sendable (NSError?) -> Void)

    func identifyVoices(
      pcm: Data, progress: @escaping @Sendable (Double) -> Void,
      completion: @escaping @Sendable (Data?) -> Void)

    // Meeting capture (ScreenCaptureKit + AVAssetWriter). One file per source.
    // The files stay on disk when capture ends or is interrupted.
    func startMeetingCapture(
      systemURL: URL,
      microphoneURL: URL,
      onLevel: @escaping @Sendable (Float, Float) -> Void,
      onMicrophoneChanged: @escaping @Sendable (String) -> Void,
      onInterrupted: @escaping @Sendable (String) -> Void,
      completion: @escaping @Sendable (String?, NSError?) -> Void
    )
    func stopMeetingCapture(completion: @escaping @Sendable () -> Void)

    // Nearby devices sheet (MultipeerConnectivity)
    func presentNearbySheet(
      on parentWindow: NSWindow,
      currentStyleJSON: @escaping @Sendable () -> Data?,
      isBusy: @escaping @Sendable () -> Bool,
      receivedAudioDisclosure: @escaping @Sendable () -> String,
      onAcceptStyleJSON: @escaping @Sendable (Data) -> String?,
      onAcceptPCM: @escaping @Sendable (Data) -> Void,
      onDismiss: @escaping @Sendable () -> Void
    )
  }

  enum MacExtrasErrorDomain {
    static let problem = "org.yapperly.problem"
    static let codeOther = 0
    static let codeNoSpeech = 1
    static let codeFinalTimeout = 2
  }
#endif
