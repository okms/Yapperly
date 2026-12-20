import Foundation
import YapperCore

#if os(iOS)
  import UIKit
#endif

/// On-device speech for the app targets. The On-device route runs either Apple's recognizer or a
/// downloaded model, and this is the one place that tells them apart.
enum OnDeviceSpeech {
  /// Downloaded models. On iPhone and iPad they sit in the App Group container, next to the other
  /// files the app shares with its keyboard. On Mac they sit in Application Support. The store
  /// keeps them out of backups.
  static let store = LocalModelStore(root: root)

  #if os(iOS)
    /// On iPhone and iPad the system downloads model files, so a download continues while the
    /// app is suspended or the screen is locked, and after the system has ended the app. Only the
    /// app creates this session, never the keyboard.
    static let transfers = SessionTransfers(
      configuration: LocalModelDownloader.backgroundConfiguration(
        identifier: (Bundle.main.bundleIdentifier ?? "Yapperly") + ".model-downloads"),
      directory: LocalModelDownloader.transferDirectory(in: store))

    @MainActor static let library = LocalModelLibrary(
      store: store, downloader: LocalModelDownloader(store: store, transfers: transfers))

    /// The system woke the app because model downloads finished without it. `completion` is the
    /// handler it passed; it runs once the downloads that the finished files belong to have been
    /// started again, which hands those files over. Checking and placing them continues after it.
    @MainActor static func finishBackgroundDownloads(_ completion: @escaping () -> Void) {
      struct Handler: @unchecked Sendable { let run: () -> Void }
      let handler = Handler(run: completion)
      // Called on the main queue after the last waiting event.
      transfers.finishBackgroundEvents {
        Task { @MainActor in
          await library.adoptTransfers()
          handler.run()
        }
      }
    }
  #else
    @MainActor static let library = LocalModelLibrary(store: store)
  #endif

  /// Picks up downloads that kept going while the app was away. For app start and each return to
  /// the front.
  @MainActor static func adoptDownloads() {
    Task { await library.adoptTransfers() }
  }

  private static let root: URL = {
    #if os(iOS)
      if let group = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String,
        let container = FileManager.default.containerURL(
          forSecurityApplicationGroupIdentifier: group)
      {
        return
          container
          .appendingPathComponent("Library", isDirectory: true)
          .appendingPathComponent("Application Support", isDirectory: true)
          .appendingPathComponent("SpeechModels", isDirectory: true)
      }
    #endif
    return URL.applicationSupportDirectory
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Yapperly", isDirectory: true)
      .appendingPathComponent("SpeechModels", isDirectory: true)
  }()

  /// Fails fast before a recording starts. For a downloaded model this only checks that its files
  /// are in place and starts loading it in the background, so recording never waits for the load.
  static func preflight(_ options: Options) async throws {
    guard let model = options.localModel else {
      #if os(macOS)
        try await MacExtrasLoader.preflightSpeech(language: options.localLanguage)
      #else
        try await LocalSpeech.preflight(language: options.localLanguage)
      #endif
      return
    }
    try requireInstalled(model)
    Task { try? await prepare(model) }
  }

  /// The settings check: proves the selected recognizer can run on this device right now.
  static func check(_ options: Options) async throws {
    guard let model = options.localModel else {
      try await preflight(options)
      return
    }
    try requireInstalled(model)
    try await prepare(model)
  }

  /// Mono 16 kHz signed 16-bit PCM in, text out. `terms` are dictionary hints for Apple speech; a
  /// downloaded model does not take them.
  static func transcribe(_ pcm: Data, options: Options, terms: [String]) async throws -> String {
    guard let model = options.localModel else {
      #if os(macOS)
        return try await MacExtrasLoader.transcribeSpeech(
          pcm, language: options.localLanguage, terms: terms)
      #else
        return try await LocalSpeech.transcribe(
          pcm, language: options.localLanguage, terms: terms)
      #endif
    }
    try requireInstalled(model)
    let directory = store.directory(for: model)
    let language = options.modelLanguage(device: Locale.preferredLanguages)
    #if os(macOS)
      return try await MacExtrasLoader.transcribeModel(
        pcm, model: model, directory: directory, language: language)
    #else
      await watchMemory()
      return try await ModelSpeech.shared.transcribe(
        pcm, model: model, directory: directory, language: language)
    #endif
  }

  /// Loads a model that just finished downloading, in the background. The first load is the slow
  /// one, and here the app is in front and nothing is waiting for it.
  static func warm(_ model: LocalModel) {
    guard store.state(of: model) == .installed else { return }
    Task { try? await prepare(model) }
  }

  /// Frees the loaded model, for example before its files are deleted.
  static func unload() async {
    #if os(macOS)
      await MacExtrasLoader.unloadModel()
    #else
      await ModelSpeech.shared.unload()
    #endif
  }

  private static func requireInstalled(_ model: LocalModel) throws {
    if let note = store.unusableNote(for: model) { throw Problem(note) }
  }

  private static func prepare(_ model: LocalModel) async throws {
    let directory = store.directory(for: model)
    #if os(macOS)
      try await MacExtrasLoader.prepareModel(model, directory: directory)
    #else
      await watchMemory()
      try await ModelSpeech.shared.prepare(model, directory: directory)
    #endif
  }

  #if os(iOS)
    @MainActor private static var memoryObserver: (any NSObjectProtocol)?

    /// A loaded model is the largest thing the app holds. Give it back when iOS asks for memory;
    /// the next dictation loads it again.
    @MainActor private static func watchMemory() {
      guard memoryObserver == nil else { return }
      memoryObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
      ) { _ in
        Task { await ModelSpeech.shared.unload() }
      }
    }
  #endif
}
