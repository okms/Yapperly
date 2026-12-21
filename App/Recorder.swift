import Foundation
import Observation
import os
#if os(iOS)
  import AVFoundation
  import ActivityKit
  import UIKit
#endif
import YapperCore

/// Isolates high-frequency audio level updates so recording views don't re-render the full screen.
@MainActor @Observable
final class MeterState {
  var history = MicrophoneHistory()
}

/// Coalesces real-time audio tap RMS callbacks without spawning a Swift Task per frame.
private final class LevelCoalescer: @unchecked Sendable {
  private let lock = NSLock()
  private var latest: Float = 0
  private var scheduled = false
  private let deliver: @MainActor @Sendable (Float) -> Void

  init(deliver: @escaping @MainActor @Sendable (Float) -> Void) {
    self.deliver = deliver
  }

  private func drain() -> Float {
    lock.lock()
    let value = latest
    latest = 0
    scheduled = false
    lock.unlock()
    return value
  }

  func push(_ rms: Float) {
    lock.lock()
    latest = max(latest, rms)
    let shouldSchedule = !scheduled
    scheduled = true
    lock.unlock()
    guard shouldSchedule else { return }
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.deliver(self.drain())
    }
  }
}

/// Coalesces high-frequency Live preview callbacks while always delivering committed text promptly.
private final class LivePreviewGate: @unchecked Sendable {
  private let lock = NSLock()
  private var lastText = ""
  private var lastSent: ContinuousClock.Instant?
  private let minInterval: Duration

  init(minInterval: Duration = .milliseconds(50)) {
    self.minInterval = minInterval
  }

  func shouldDeliver(_ result: Transcript) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let now = ContinuousClock.now
    if result.text != lastText || result.draft.isEmpty {
      lastText = result.text
      lastSent = now
      return true
    }
    if let lastSent, lastSent.duration(to: now) < minInterval {
      return false
    }
    lastSent = now
    return true
  }
}

/// Thread-safe holder so start/connect/encode stages can record monotonic timestamps off `@MainActor`.
private final class WaterfallTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var waterfall: DictationWaterfall

  init(route: Route, start: ContinuousClock.Instant = .now) {
    waterfall = DictationWaterfall(route: route, start: start)
  }

  func mark(_ stage: DictationWaterfall.Stage, at instant: ContinuousClock.Instant = .now) {
    lock.lock()
    waterfall.mark(stage, at: instant)
    lock.unlock()
  }

  func markOnce(_ stage: DictationWaterfall.Stage, at instant: ContinuousClock.Instant = .now) {
    lock.lock()
    waterfall.markOnce(stage, at: instant)
    lock.unlock()
  }

  func timings() -> DictationTimings {
    lock.lock()
    defer { lock.unlock() }
    return waterfall.timings()
  }
}

@MainActor @Observable
final class Recorder {
  static let shared = Recorder()
  /// Per-take stage timings: route and milliseconds only, never words or audio.
  nonisolated static let timingLog = Logger(subsystem: "org.yapperly.app", category: "timing")
  private static let liveEndPadding = Data(repeating: 0, count: 12800)
  private static let encodeQueue = DispatchQueue(label: "yapperly.m4a.encode", qos: .utility)

  /// Scales cleanup soft deadline from 4 s for short dictations up to 12 s for long takes.
  fileprivate static func cleanupSoftTimeout(for text: String) -> Duration {
    let ms = min(12_000, max(4_000, 4_000 + (text.count / 250) * 1_000))
    return .milliseconds(ms)
  }

  /// Speech meters on every platform receive captured frames directly, outside observation,
  /// so a meter redraws without invalidating the views around it.
  @ObservationIgnored private var speechObservers: [UUID: @MainActor (Frame) -> Void] = [:]

  func addSpeechObserver(_ observer: @escaping @MainActor (Frame) -> Void) -> UUID {
    let id = UUID()
    speechObservers[id] = observer
    return id
  }

  func removeSpeechObserver(_ id: UUID) {
    speechObservers.removeValue(forKey: id)
  }

  private func updateSpeechMeter(_ frame: Frame) {
    guard flow.phase == .recording, !speechObservers.isEmpty else { return }
    for observer in speechObservers.values { observer(frame) }
  }

  #if os(macOS)
    @ObservationIgnored private var stateObservers: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var waveformObservers: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored var onStateChange: (@MainActor () -> Void)?

    @ObservationIgnored var onWaveform: (@MainActor () -> Void)?

    @discardableResult
    func addStateObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
      let id = UUID()
      stateObservers[id] = observer
      return id
    }

    func removeStateObserver(_ id: UUID) {
      stateObservers.removeValue(forKey: id)
    }

    @discardableResult
    func addWaveformObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
      let id = UUID()
      waveformObservers[id] = observer
      return id
    }

    func removeWaveformObserver(_ id: UUID) {
      waveformObservers.removeValue(forKey: id)
    }

    private func notifyState() {
      onStateChange?()
      for observer in stateObservers.values { observer() }
    }

    private func notifyWaveform() {
      onWaveform?()
      for observer in waveformObservers.values { observer() }
    }
  #else
    private func notifyState() {}
    private func notifyWaveform() {}
  #endif

  @ObservationIgnored private var cachedRulesSource: String?
  @ObservationIgnored private var cachedRules: WritingRules?

  private func compiledRules(for source: String) throws -> WritingRules {
    if cachedRulesSource == source, let cachedRules { return cachedRules }
    let rules = try WritingRules(source)
    cachedRulesSource = source
    cachedRules = rules
    return rules
  }

  @ObservationIgnored private var _style: StudioStyle?
  var style: StudioStyle {
    get {
      access(keyPath: \.style)
      if let _style { return _style }
      let loaded =
        (UserDefaults.standard.data(forKey: "studioStyle").flatMap {
          try? JSONDecoder().decode(StudioStyle.self, from: $0).validated()
        }) ?? StudioStyle()
      _style = loaded
      return loaded
    }
    set {
      withMutation(keyPath: \.style) {
        _style = newValue
      }
      cachedRulesSource = nil
      cachedRules = nil
      notifyState()
    }
  }

  @ObservationIgnored private var _library: TakeLibrary?
  var library: TakeLibrary {
    if let _library { return _library }
    let created = TakeLibrary()
    _library = created
    return created
  }
  let meter = MeterState()
  var microphoneHistory: MicrophoneHistory { meter.history }
  var failed: FailedTake? {
    didSet { notifyState() }
  }
  private var retrySettings: Options?
  private var pendingDelivery: UUID?
  private var copyOnFinish = false
  private var sendAfterFinish = false
  private var translateOnFinish = false
  private var translationTargetOverride: TranslationTarget?
  private(set) var activeTranslationTarget: TranslationTarget? {
    didSet { if oldValue != activeTranslationTarget { notifyState() } }
  }
  var translation: MacTranslationPair? {
    didSet { if oldValue != translation { notifyState() } }
  }
  #if os(macOS)
    private var cursorSwap: (target: MacTarget, state: MacCursorSwap)?
    private(set) var swappingCursor = false {
      didSet { if oldValue != swappingCursor { notifyState() } }
    }
    var cursorSwapTitle: String? { cursorSwap?.state.swapButtonTitle }
  #endif
  private(set) var translatingTranscript = false {
    didSet { if oldValue != translatingTranscript { notifyState() } }
  }
  private var transcriptTranslationID = UUID()
  #if os(iOS)
    var activity: String?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    private(set) var preparationLocale: Locale?
    private(set) var preparationMessage = ""

    func prepareKeyboardSpeech(for selection: Options? = nil) {
      guard #available(iOS 26.0, *) else { return }
      let locale = (selection ?? options).keyboardPreparationLocale
      if preparationLocale == locale, preparationTask != nil { return }
      preparationTask?.cancel()
      preparationTask = nil
      preparationLocale = locale
      preparationMessage = ""
      guard let locale else { return }
      preparationMessage = "Preparing Apple speech…"
      preparationTask = Task {
        do {
          try await KeyboardSpeech.prepare(locale: locale)
          guard !Task.isCancelled else { return }
          preparationMessage = "Apple speech is ready."
        } catch {
          guard !Task.isCancelled else { return }
          preparationMessage = error.localizedDescription
        }
        preparationTask = nil
      }
    }

    private var publishedSignature: KeyboardSignature?
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var handoffObserver: Bridge.HandoffObserver?
    @ObservationIgnored private var lastAccessRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var lastPreviewWrite: ContinuousClock.Instant?
  #endif

  func saveStyle(_ value: StudioStyle) throws {
    let value = try value.validated()
    let compiled = try WritingRules(value.rules)
    UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "studioStyle")
    style = value
    cachedRulesSource = value.rules
    cachedRules = compiled
    failed = nil
    #if os(iOS)
      publishedSignature = nil
      UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
      if #available(iOS 26.0, *) {
        syncKeyboardProfiles(hasKey: consent.hasKey)
      }
    #endif
  }

  var options: Options {
    didSet { notifyState() }
  }
  var modal = false
  var showingSetup = false {
    didSet { notifyState() }
  }
  var showingExtras = false {
    didSet { notifyState() }
  }
  private(set) var consent = Consent(hasKey: false, microphone: .unknown) {
    didSet { notifyState() }
  }

  init() {
    let savedData = UserDefaults.standard.data(forKey: "options")
    let decodedOptions =
      savedData.flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
    self.options = decodedOptions
    let previouslySeen = UserDefaults.standard.bool(forKey: "welcomeSeen")
    let hasSavedOptions = savedData != nil
    #if os(macOS)
      // Avoid synchronous Keychain and AVCaptureDevice IPC on the launch path.
      if !previouslySeen && !hasSavedOptions {
        consent = Consent(hasKey: decodedOptions.route.isLocal, microphone: .unknown)
        showingSetup = consent.showWelcome(previouslySeen: false, savedOptions: false)
      } else {
        let hasKey: Bool
        if decodedOptions.route.isLocal {
          hasKey = true
        } else if let account = try? decodedOptions.account, let cached = Vault.cachedContains(account) {
          hasKey = cached
        } else {
          hasKey = hasSavedOptions
        }
        consent = Consent(hasKey: hasKey, microphone: AccessGuide.cachedLaunchMicrophone)
        showingSetup = false
      }
    #elseif os(iOS)
      // Avoid synchronous Keychain & App Group IPC on cold launch after first setup.
      let microphone = AccessGuide.microphone
      if previouslySeen || hasSavedOptions {
        let hintedKey = decodedOptions.route.isLocal || UserDefaults.standard.bool(forKey: "lastHasKey")
        consent = Consent(hasKey: hintedKey, microphone: microphone)
        showingSetup = false
      } else {
        let hasKey = decodedOptions.route.isLocal
          || ((try? decodedOptions.account).map(Vault.contains) ?? false)
        UserDefaults.standard.set(hasKey, forKey: "lastHasKey")
        consent = Consent(hasKey: hasKey, microphone: microphone)
        showingSetup = consent.showWelcome(previouslySeen: false, savedOptions: false)
      }
    #else
      refreshAccess()
      showingSetup = consent.showWelcome(
        previouslySeen: previouslySeen,
        savedOptions: hasSavedOptions)
    #endif
  }

  func refreshAccessIfNeeded() {
    #if os(iOS)
      if let last = lastAccessRefresh, last.duration(to: .now) < .milliseconds(500) { return }
    #endif
    refreshAccess()
  }

  func refreshAccess(fast: Bool = false) {
    let hasKey: Bool
    if options.route.isLocal {
      hasKey = true
    } else if let account = try? options.account {
      if fast, let cached = Vault.cachedContains(account) {
        hasKey = cached
      } else {
        hasKey = Vault.contains(account)
      }
    } else {
      hasKey = false
    }
    let microphone = AccessGuide.microphone
    #if os(iOS)
      lastAccessRefresh = .now
      UserDefaults.standard.set(hasKey, forKey: "lastHasKey")
      Bridge.microphoneAllowed = microphone == .allowed
      if #available(iOS 26.0, *) {
        syncKeyboardProfiles(hasKey: hasKey)
      }
    #endif
    consent = Consent(hasKey: hasKey, microphone: microphone)
  }

  #if os(iOS)
    private struct KeyboardSignature: Codable, Equatable {
      let route: Route
      let model: String
      let base: String
      let languages: [String]
      let cursorContext: Bool
      let shortcuts: [Route]
      let translation: TranslationTarget?
      let polish: Bool?
      let instruction: String?
      let presets: [KeyboardPresetChoice]?
      let presetInstructions: [UUID: String]?
      let activePreset: UUID?
      let textEditor: Editor?
      let textModel: String
      let textBase: String
      let writingRules: String
      // Nil while on, so the default signature matches the one saved before the option existed.
      let plainMicrophone: Bool?
      let vocabulary: String
      let rules: String
      let speechInstructions: [ModelInstruction]
      // Nil while off, like the other additions, so only a real change republishes.
      let sharesVocabulary: Bool?

      init(_ options: Options, style: StudioStyle) {
        sharesVocabulary = style.sharesVocabulary ? true : nil
        plainMicrophone = options.voiceIsolation ? nil : true
        route = options.route
        model = options.model
        base = options.route == .compatible ? options.base : ""
        languages = options.languageChoices
        cursorContext = options.cursorContext
        shortcuts = options.optionalKeyboardRoutes.filter { options.hasKeyboardShortcut($0) }
        translation = options.translate ? options.translationTarget : nil
        polish = options.polish ? true : nil
        instruction = options.polish ? options.instruction : nil
        let presetChoices = style.presets.map {
          KeyboardPresetChoice(id: $0.id, name: $0.name, skipsCleanup: $0.skipsCleanup)
        }
        presets = presetChoices.isEmpty ? nil : presetChoices
        if options.polish {
          let map = Dictionary(
            uniqueKeysWithValues: style.presets.compactMap { preset -> (UUID, String)? in
              guard !preset.skipsCleanup else { return nil }
              let trimmed = preset.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
              return trimmed.isEmpty ? nil : (preset.id, preset.instruction)
            })
          presetInstructions = map.isEmpty ? nil : map
        } else {
          presetInstructions = nil
        }
        activePreset = style.active
        let usesText = options.translate || options.polish
        textEditor = usesText ? options.editor : nil
        textModel = usesText ? options.textModel : ""
        textBase = usesText && options.editor == .compatible ? options.base : ""
        writingRules = usesText ? options.writingRules : ""
        vocabulary = style.vocabulary
        rules = style.rules
        speechInstructions = style.modelInstructions.filter { $0.role == .speech }
      }
    }

    @available(iOS 26.0, *)
    private func syncKeyboardProfiles(hasKey: Bool) {
      if !hasKey {
        publishTask?.cancel()
        publishTask = nil
        publishedSignature = nil
        UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
        if Bridge.hasPublishedKeyboard {
          do { try Bridge.clearProvider() }
          catch { notice = "Keyboard setup unavailable. Unlock your phone and reopen Yapperly." }
        }
        return
      }
      let styleSnapshot = style
      let sigValue = KeyboardSignature(options, style: styleSnapshot)
      if publishedSignature == sigValue, Bridge.hasPublishedKeyboard {
        return
      }
      let snapshot = options
      let signature = try? JSONEncoder().encode(sigValue)
      if let signature,
        Bridge.hasPublishedKeyboard,
        UserDefaults.standard.data(forKey: "publishedKeyboardSignature") == signature
      {
        publishedSignature = sigValue
        return
      }
      publishTask?.cancel()
      publishTask = Task.detached(priority: .utility) { [weak self] in
        do {
          let profiles = try snapshot.keyboardProfiles(style: styleSnapshot, key: Vault.read)
          let translator = snapshot.keyboardTranslator(key: Vault.read)
          let cleaner = snapshot.keyboardCleaner(style: styleSnapshot, key: Vault.read)
          let presets = styleSnapshot.presets.map {
            KeyboardPresetChoice(id: $0.id, name: $0.name, skipsCleanup: $0.skipsCleanup)
          }
          try Task.checkCancellation()
          try Bridge.publish(
            profiles, translator: translator, cleaner: cleaner,
            presets: presets, selectedPresetID: styleSnapshot.active)
          await MainActor.run {
            guard let self, KeyboardSignature(self.options, style: self.style) == sigValue else {
              return
            }
            self.publishedSignature = sigValue
            if let signature {
              UserDefaults.standard.set(signature, forKey: "publishedKeyboardSignature")
            }
          }
        } catch is CancellationError {
          return
        } catch {
          try? Bridge.clearProvider()
          await MainActor.run {
            guard let self else { return }
            self.publishedSignature = nil
            UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
            self.notice = "Keyboard setup unavailable. Unlock your phone and reopen Yapperly."
          }
        }
      }
    }
  #endif

  func exitSetup() {
    UserDefaults.standard.set(true, forKey: "welcomeSeen")
    #if os(macOS)
      let hasKey: Bool
      if options.route.isLocal {
        hasKey = true
      } else if let account = try? options.account, let cached = Vault.cachedContains(account) {
        hasKey = cached
      } else {
        hasKey = false
      }
      consent = Consent(hasKey: hasKey, microphone: AccessGuide.cachedLaunchMicrophone)
    #else
      refreshAccess()
    #endif
    showingSetup = false
  }

  var flow = Flow() {
    didSet { notifyState() }
  }
  var text = "" {
    didSet {
      if oldValue != text {
        wordCount = text.split(whereSeparator: \.isWhitespace).count
        if let pair = translation, !pair.matches(text) {
          translation = nil
        }
        #if os(iOS)
          if let pendingDelivery {
            Bridge.invalidateDelivery(pendingDelivery)
            self.pendingDelivery = nil
          }
        #endif
        notifyState()
      }
    }
  }
  private(set) var wordCount = 0
  var original = "" {
    didSet { if oldValue != original { notifyState() } }
  }
  var draft = "" {
    didSet { if oldValue != draft { notifyState() } }
  }
  var notice = "" {
    didSet { if oldValue != notice { notifyState() } }
  }
  var seconds = 0 {
    didSet { if oldValue != seconds { notifyState() } }
  }
  var busy: Bool { flow.phase != .idle }
  @ObservationIgnored private(set) var lastTimings: DictationTimings?
  private let mic = Microphone()
  private var work: Task<Void, Never>?
  private var stream: (any LiveTransport)?
  private var livePump: LiveAudioPump?
  private var clock: Task<Void, Never>?
  @ObservationIgnored private var startWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
  private(set) var keyboard = false
  #if os(iOS)
    private var background = UIBackgroundTaskIdentifier.invalid
  #else
    var shortcutTesting = false
    var shortcutDetected = false {
      didSet { if oldValue != shortcutDetected { notifyState() } }
    }
    private var destination: MacTarget?
    private var shortcutStarted = ContinuousClock.now

    private var hasPreview: Bool {
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func endEmptyShortcut() {
      shortcutResult = "No speech detected"
      cancel()
    }
    var shortcutResult = "" {
      didSet { if oldValue != shortcutResult { notifyState() } }
    }
  #endif
  private(set) var completedTakeCount = 0 {
    didSet { if oldValue != completedTakeCount { notifyState() } }
  }

  func waitUntilStarted(_ id: UUID) async {
    guard flow.id == id && flow.phase == .preparing else { return }
    await withCheckedContinuation { continuation in
      if flow.id != id || flow.phase != .preparing {
        continuation.resume()
        return
      }
      startWaiters.append((id, continuation))
    }
  }

  private func signalStartWaiters(for id: UUID? = nil) {
    guard !startWaiters.isEmpty else { return }
    let remaining: [(id: UUID, continuation: CheckedContinuation<Void, Never>)]
    if let id {
      var keep = [(id: UUID, continuation: CheckedContinuation<Void, Never>)]()
      for entry in startWaiters {
        if entry.id == id { entry.continuation.resume() } else { keep.append(entry) }
      }
      remaining = keep
    } else {
      for entry in startWaiters { entry.continuation.resume() }
      remaining = []
    }
    startWaiters = remaining
  }

  func save(_ value: Options) throws {
    let value = try value.forStorage()
    UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "options")
    if value != options {
      failed = nil
      #if os(iOS)
        publishedSignature = nil
        UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
      #endif
    }
    options = value
    #if os(iOS)
      prepareKeyboardSpeech()
    #endif
    refreshAccess()
  }

    #if os(iOS)
      static func bindListeningActivityActions() {
        ListeningActivityController.onActivityAction = { sessionID, action in
          let rec = Recorder.shared
          guard rec.flow.id == sessionID else { return }
          switch action {
          case .stop:
            if rec.flow.phase == .recording { rec.stop() }
          case .cancel:
            if rec.flow.canCancel { rec.cancel() }
          }
        }
      }
    #endif
  func start(
    keyboard: Bool = false, copy: Bool = false, atCursor: Bool = false,
    translate: Bool = false, target: TranslationTarget? = nil, presetOverride: UUID? = nil,
    refresh: Bool = true
  ) {
    guard !busy, !translatingTranscript, !modal, !showingSetup, !showingExtras else { return }
    if refresh { refreshAccess() }
    switch consent.next {
    case .provider:
      showingSetup = true
      return
    case .settings:
      AccessGuide.openMicrophoneSettings()
      return
    case .restricted:
      notice = "Microphone access is restricted on this device."
      return
    case .record, .request: break
    }
    guard let id = try? flow.begin() else { return }
    let triggerInstant = ContinuousClock.now
    self.keyboard = keyboard
    copyOnFinish = copy
    translateOnFinish = translate
    translationTargetOverride = target
    activeTranslationTarget = nil
    translation = nil
    #if os(macOS)
      cursorSwap = nil
      swappingCursor = false
    #endif
    failed = nil
    notice = ""
    var appID: String?
    #if os(macOS)
      let playedStartCue: Bool
      if AccessGuide.microphone == .allowed {
        MacAccess.play("Pop")
        playedStartCue = true
      } else {
        playedStartCue = false
      }
      let wantsDomainMatch = style.presets.contains(where: { !$0.urlDomains.isEmpty })
      let wantsSelectedCommand =
        options.cursorContext && options.polish && MacAccess.selectedTextCommands
      destination = atCursor
        ? MacTarget(
          captureContext: options.cursorContext,
          captureURLHost: wantsDomainMatch,
          captureSelectedText: wantsSelectedCommand)
        : nil
      let target = destination
      // Captured for every cursor take and passed on only when the app option is on.
      let appContext = destination.map {
        AppContext(name: $0.appName ?? "", bundleID: $0.bundleID ?? "")
      }
      if let destination {
        appID = destination.bundleID
        shortcutResult = "Cancelled"
        CapturePanel.show(self, on: destination.screen)
      }
      let inMeeting = MacMeetingSession.shared.isRecording
      if let lidWarning = ClamshellPolicy.warning(
        lidClosed: MacAccess.isLidClosed,
        isBuiltInMic: AudioInput.activeInputIsBuiltIn(),
        isMeeting: inMeeting)
      {
        notice = lidWarning
      }
      if !inMeeting {
        MacMediaDucker.shared.duckIfEnabled()
      }
      let modeContext = ModeContext(bundleID: appID, urlHost: destination?.urlHost)
    #else
      let playedStartCue = false
      let appContext: AppContext? = nil
      let modeContext = ModeContext()
    #endif
    var effectiveStyle = style
    if let presetOverride { effectiveStyle.active = presetOverride }
    let config = effectiveStyle.configured(options, for: modeContext)
    let activePresetName = effectiveStyle.selected(for: modeContext)?.name
    #if os(macOS)
      work = Task { [target, appContext] in
        await self.record(
          id, config, source: .microphone, target: target, app: appContext,
          presetName: activePresetName,
          triggeredAt: triggerInstant, playedStartCue: playedStartCue)
      }
    #else
      work = Task { [appContext] in
        await self.record(
          id, config, source: .microphone, app: appContext,
          presetName: activePresetName,
          triggeredAt: triggerInstant, playedStartCue: playedStartCue)
      }
    #endif
  }

  private enum Source {
    case microphone, audio(Data), file(URL)
    var isMicrophone: Bool {
      if case .microphone = self { return true }
      return false
    }
  }

  func importPCM(_ pcm: Data) { process(.audio(pcm), using: style.configured(options)) }
  func importFile(_ url: URL) { process(.file(url), using: style.configured(options)) }

  func applyLocalTransforms(_ input: String, using currentStyle: StudioStyle) throws -> String {
    var output = input
    let offlineConfig = currentStyle.offlineTransformConfig
    if offlineConfig.isActive {
      output = OfflineTransform.apply(output, config: offlineConfig)
    }
    if currentStyle.fuzzyVocabulary {
      let terms = currentStyle.spellingTerms
      if !terms.isEmpty {
        output = FuzzyVocabMatcher(terms: terms).apply(output)
      }
    }
    output = try compiledRules(for: currentStyle.rules).apply(output)
    return output
  }

  /// Reprocesses a saved history entry with local transforms and optional cloud cleanup
  /// (only when cleanup is already enabled in Settings and the selected preset does not skip it).
  func reprocess(_ take: Take, presetID: UUID?, localOnly: Bool = false) async throws -> Take {
    guard !busy else { throw Problem("Finish the active recording before reprocessing history.") }
    var targetStyle = style
    targetStyle.active = presetID
    let chosenPreset = presetID.flatMap { id in targetStyle.presets.first { $0.id == id } }
    var result = take.text
    if !localOnly {
      let config = targetStyle.configured(options)
      if config.polish {
        let editorKey = try Vault.read(config.editorAccount)
        let edited = try await Client.polish(
          result, options: config, key: editorKey,
          stream: true, softTimeout: Self.cleanupSoftTimeout(for: result))
        if !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          result = edited
        }
      }
    }
    let transformed = try applyLocalTransforms(result, using: targetStyle)
    if !transformed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      result = transformed
    }
    let updated = try library.store.updateText(
      id: take.id, text: result, presetName: chosenPreset?.name)
    return updated ?? Take(
      id: take.id, date: take.date, text: result, hasAudio: take.hasAudio,
      durationSeconds: take.durationSeconds, routeName: take.routeName,
      modelName: take.modelName, presetName: chosenPreset?.name ?? take.presetName)
  }
  func retry() {
    guard let failed, options == retrySettings, failed.permits(failed.options) else {
      self.failed = nil
      notice = "The recording expired."
      return
    }
    process(.audio(failed.pcm), using: failed.options)
  }
  private func process(_ input: Source, using config: Options) {
    guard !busy, !translatingTranscript, let id = try? flow.begin() else { return }
    keyboard = false
    copyOnFinish = false
    translateOnFinish = false
    translationTargetOverride = nil
    translation = nil
    notice = ""
    failed = nil
    seconds = 0
    work = Task { await self.record(id, config, source: input) }
  }

  #if os(macOS)
    private func record(
      _ id: UUID, _ config: Options, source: Source, target: MacTarget? = nil,
      app: AppContext? = nil, presetName: String? = nil,
      triggeredAt: ContinuousClock.Instant = .now,
      playedStartCue: Bool = false
    ) async {
      await recordCore(
        id, config, source: source,
        resolveContext: { await target?.resolvedCursorContext() },
        app: app, presetName: presetName,
        triggeredAt: triggeredAt, playedStartCue: playedStartCue)
    }
  #else
    private func record(
      _ id: UUID, _ config: Options, source: Source,
      app: AppContext? = nil, presetName: String? = nil,
      triggeredAt: ContinuousClock.Instant = .now,
      playedStartCue: Bool = false
    ) async {
      await recordCore(
        id, config, source: source,
        resolveContext: { nil },
        app: app, presetName: presetName,
        triggeredAt: triggeredAt, playedStartCue: playedStartCue)
    }
  #endif

  private func recordCore(
    _ id: UUID, _ config: Options, source: Source,
    resolveContext: @escaping @MainActor () async -> CursorContext?,
    app: AppContext? = nil, presetName: String? = nil,
    triggeredAt: ContinuousClock.Instant = .now,
    playedStartCue: Bool = false
  ) async {
    #if os(macOS)
      defer {
        if source.isMicrophone { MacMediaDucker.shared.restoreIfDucked() }
      }
    #endif
    let waterfall = WaterfallTracker(route: config.route, start: triggeredAt)
    let activeApp = config.appContext ? app : nil
    var current: (any LiveTransport)?
    var activePump: LiveAudioPump?
    var streamingEncoder: StreamingM4AEncoder?
    var pcm = Data()
    var consumed = 0
    #if os(macOS)
      let filterPauses = destination != nil && source.isMicrophone && !config.route.isLocal
    #else
      let filterPauses = source.isMicrophone && !config.route.isLocal
    #endif
    // Avoid retaining a second unfiltered copy of PCM unless audio history is enabled.
    let retainOriginalPCM = !filterPauses || library.mode == .audio
    var filtered = Data()
    // Microphone frames of a batch take collect here, off the main actor.
    var captured = CapturedAudio(filterPauses: filterPauses, retainOriginalPCM: retainOriginalPCM)
    // True while a batch capture is still collecting into `captured`, so a failure keeps its audio.
    var capturePending = false
    var capture: AsyncThrowingStream<Frame, Error>?
    if case .audio(let data) = source { pcm = data }
    let contextTask: Task<CursorContext?, Never>? =
      config.cursorContext
      ? Task { @MainActor in await resolveContext() }
      : nil
    do {
      try Task.checkCancellation()
      _ = try config.route.resolve(config.model)
      let speechAccount = config.route.isLocal ? nil : try config.account
      let editorAccount = config.usesTextProvider ? (try? config.editorAccount) : nil
      let credentials: (speechKey: String, editorKey: Result<String, Error>?) =
        try await Task.detached(priority: .userInitiated) {
          let key = try speechAccount.map { try Vault.read($0) } ?? ""
          let prefetchedEditor: Result<String, Error>?
          if let editorAccount {
            if editorAccount == speechAccount {
              prefetchedEditor = .success(key)
            } else {
              prefetchedEditor = Result { try Vault.read(editorAccount) }
            }
          } else {
            prefetchedEditor = nil
          }
          return (key, prefetchedEditor)
        }.value
      let key = credentials.speechKey
      let prefetchedEditorKey = credentials.editorKey
      guard config.route.isLocal || !key.isEmpty else {
        throw Problem("Add your API key in Settings to start.")
      }
      if config.route.isLocal { try await OnDeviceSpeech.preflight(config) }
      try Task.checkCancellation()
      #if os(iOS)
        lastPreviewWrite = nil
      #endif
      let incrementalCleaner: LiveIncrementalCleaner? = {
        guard config.route.isLive, config.polish, !translateOnFinish,
          !config.cursorContext, !config.appContext,
          case .success(let editorKey) = prefetchedEditorKey, !editorKey.isEmpty
        else { return nil }
        return LiveIncrementalCleaner(options: config, key: editorKey)
      }()
      defer { incrementalCleaner?.cancel() }
      let previewGate = LivePreviewGate()
      let onLiveUpdate: @Sendable (Transcript) -> Void = {
        [weak self, previewGate, incrementalCleaner] result in
        // Stops at the first visible character, so later, longer updates stay cheap.
        if result.text.contains(where: { !$0.isWhitespace })
          || result.draft.contains(where: { !$0.isWhitespace })
        {
          waterfall.markOnce(.firstText)
        }
        guard previewGate.shouldDeliver(result) else { return }
        Task { @MainActor in
          guard let self, self.flow.id == id, self.original.isEmpty else { return }
          self.text = result.text
          self.draft = result.draft
          if !result.text.isEmpty {
            incrementalCleaner?.ingest(result.text)
          }
          #if os(iOS)
            if self.keyboard && self.flow.phase == .recording {
              let now = ContinuousClock.now
              if self.lastPreviewWrite == nil || self.lastPreviewWrite!.duration(to: now) >= .milliseconds(200) {
                self.lastPreviewWrite = now
                let snippet = String((result.text + " " + result.draft).suffix(200))
                Task.detached(priority: .utility) { Bridge.preview(id, text: snippet) }
              }
            }
          #endif
        }
      }

      switch source {
      case .microphone:
        let priorAccess = AccessGuide.microphone
        let access = priorAccess == .allowed ? .allowed : await AccessGuide.requestMicrophone()
        try Task.checkCancellation()
        if priorAccess != access { refreshAccess() }
        switch access {
        case .allowed: break
        case .denied: throw Problem("Allow microphone access in Settings.")
        case .restricted: throw Problem("Microphone access is restricted on this device.")
        case .unknown: throw Problem("Microphone permission is still undecided. Try recording again.")
        }
        waterfall.mark(.accessChecked)

        if config.route.isLive {
          // Overlap Live TLS/WebSocket handshake with microphone startup on both macOS and iOS,
          // even when pause filtering is active; initial frames buffer and replay in order.
          let batchBytes = (config.route == .live || config.route == .openAILive) ? 1_920 : 1_280
          let pump = LiveAudioPump(
            filterPauses: filterPauses,
            retainOriginalPCM: retainOriginalPCM,
            needsTrailingSilence: config.route.needsTrailingSilence,
            batchBytes: batchBytes
          ) {
            waterfall.mark(.liveConnecting)
            let resolvedContext = await contextTask?.value
            let socket = try Client.live(config.route, key: key)
            try await withTaskCancellationHandler {
              try await socket.open(config, context: resolvedContext, update: onLiveUpdate)
            } onCancel: {
              Task { await socket.close() }
            }
            waterfall.mark(.liveReady)
            return socket
          }
          activePump = pump
          livePump = pump
          await pump.startConnecting()
        } else if !config.route.isLocal {
          Client.preconnectSpeech(config)
          if Wire.supportsM4ABatch(config.route) {
            streamingEncoder = StreamingM4AEncoder()
          }
        }
        // Warm the text host for cleanup or translation; iPhone and iPad can translate on finish too.
        if config.usesTextProvider, let editorKey = try? prefetchedEditorKey?.get(), !editorKey.isEmpty {
          Client.preconnectText(config)
        }

        meter.history.reset()
        notifyWaveform()
        // Meter at capture time, even while a Live handshake or network write is pending.
        let meterState = meter
        let coalescer = LevelCoalescer { [weak self] rms in
          guard let self, self.flow.id == id, self.flow.phase == .recording else { return }
          meterState.history.append(rms: rms)
          self.notifyWaveform()
        }
        capture = try await mic.startAsync(voiceIsolation: config.voiceIsolation) { rms in
          coalescer.push(rms)
        }
        guard flow.started(id) else {
          streamingEncoder?.cancel()
          streamingEncoder = nil
          if let pump = activePump {
            livePump = nil
            await pump.cancel()
          }
          signalStartWaiters(for: id)
          return
        }
        waterfall.mark(.micStarted)
        signalStartWaiters(for: id)
        #if os(iOS)
          if keyboard || Bridge.hasHandoffFile { Bridge.clear() }
          if keyboard { try Bridge.send(Handoff(id: id, action: .recording)) }
        #else
          shortcutStarted = .now
          if !playedStartCue { MacAccess.play("Pop") }
        #endif
        seconds = 0
        startClock(id)
      case .file(let url):
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
          pcm = try await MacExtrasLoader.decodeMedia(fileAt: url)
        #else
          pcm = try await LocalSpeech.decodeMedia(fileAt: url)
        #endif
      case .audio: break
      }
      try Task.checkCancellation()
      if capture == nil {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= 230_400_000 else {
          throw Problem("Choose a valid recording up to two hours long.")
        }
        guard flow.started(id), flow.stop() else {
          signalStartWaiters(for: id)
          return
        }
        signalStartWaiters(for: id)
        seconds = pcm.count / 32000
      }
      text = ""
      draft = ""
      original = ""

      if let capture {
        // Frames are read off the main actor: the pump reads a Live take's on its own actor.
        // Main-actor work per frame is only what observers need, handed over without waiting.
        let speechRelay = MainActorRelay<Frame> { [weak self] frames in
          guard let self, self.flow.id == id else { return }
          for frame in frames { self.updateSpeechMeter(frame) }
        }
        let onFrame: @Sendable (Frame) -> Void = { frame in
          waterfall.markOnce(.firstFrame)
          speechRelay.push(frame)
        }
        if let pump = activePump {
          try await pump.consume(capture, onFrame: onFrame)
        } else {
          let encoder = streamingEncoder
          let encodeQueue = Self.encodeQueue
          capturePending = true
          try await captured.drain(capture, onFrame: onFrame) { audio in
            if let encoder { encodeQueue.async { encoder.append(audio) } }
          }
          pcm = captured.originalPCM
          filtered = captured.filteredPCM
          // The take owns the audio now; the collector lets go so memory frees with the take.
          captured = CapturedAudio(filterPauses: filterPauses, retainOriginalPCM: retainOriginalPCM)
          capturePending = false
        }
      } else if config.route.isLive {
        let resolvedContext = await contextTask?.value
        waterfall.mark(.liveConnecting)
        let socket = try Client.live(config.route, key: key)
        stream = socket
        current = socket
        try await socket.open(config, context: resolvedContext, update: onLiveUpdate)
        waterfall.mark(.liveReady)
        while consumed < pcm.count {
          try Task.checkCancellation()
          let end = min(consumed + 32_000, pcm.count)
          try await socket.write(pcm[consumed..<end])
          consumed = end
        }
      }
      try Task.checkCancellation()
      guard flow.phase == .finishing else { throw Problem("Recording stopped unexpectedly.") }
      waterfall.mark(.stopped)

      let activeContext = await contextTask?.value
      let raw: String
      if let pump = activePump {
        let finished = try await pump.finish()
        raw = finished.transcript
        pcm = finished.audio.originalPCM
        filtered = finished.audio.filteredPCM
        livePump = nil
        activePump = nil
      } else {
        let upload = filterPauses ? filtered : pcm
        if filterPauses && upload.isEmpty {
          streamingEncoder?.cancel()
          streamingEncoder = nil
          if let socket = current ?? stream {
            await socket.close()
            stream = nil
            current = nil
          }
          throw Problem("No speech detected.", reason: .noSpeech)
        }
        if let current {
          streamingEncoder?.cancel()
          streamingEncoder = nil
          let padBytes = config.route.needsTrailingSilence
            ? (filterPauses ? captured.trailingSilenceNeeded : Self.liveEndPadding.count) : 0
          if padBytes > 0 {
            let padding = padBytes == Self.liveEndPadding.count
              ? Self.liveEndPadding : Data(repeating: 0, count: padBytes)
            try await current.write(padding)
          }
          raw = try await current.finish()
          let closing = current
          Task { await closing.close() }
        } else {
          let terms = config.route.isLocal
            ? CursorContext.speechKeyterms(for: activeContext, extra: config.vocabularyHints, limit: 100)
            : []
          let ranges = AudioSegments.ranges(in: upload, seconds: config.segmentSeconds)
          guard !ranges.isEmpty else {
            streamingEncoder?.cancel()
            streamingEncoder = nil
            throw Problem("No audio captured.")
          }
          if config.route.isLocal || ranges.count == 1 {
            let preEncoded: EncodedAudio?
            if !config.route.isLocal, ranges.count == 1, let encoder = streamingEncoder {
              streamingEncoder = nil
              preEncoded = await withCheckedContinuation { continuation in
                Self.encodeQueue.async { continuation.resume(returning: encoder.finish()) }
              }
              waterfall.mark(.encoded)
            } else {
              streamingEncoder?.cancel()
              streamingEncoder = nil
              preEncoded = nil
            }
            var parts = [String]()
            for range in ranges {
              try Task.checkCancellation()
              let segment = upload[range]
              if config.route.isLocal {
                parts.append(
                  try await OnDeviceSpeech.transcribe(
                    Data(segment), options: config, terms: terms))
              } else {
                parts.append(
                  try await Client.batch(
                    config, key: key, pcm: segment, context: activeContext, preEncoded: preEncoded))
              }
              try Task.checkCancellation()
              if ranges.count > 1 { text = parts.joined(separator: " ") }
            }
            raw = parts.joined(separator: " ")
          } else {
            streamingEncoder?.cancel()
            streamingEncoder = nil
            // Upload independent cloud batch segments with bounded concurrency (max 3 in flight).
            let maxConcurrent = 3
            var parts = Array(repeating: "", count: ranges.count)
            try await withThrowingTaskGroup(of: (Int, String).self) { group in
              var nextIndex = 0
              for _ in 0..<min(maxConcurrent, ranges.count) {
                let idx = nextIndex
                let segment = upload[ranges[idx]]
                nextIndex += 1
                group.addTask {
                  try Task.checkCancellation()
                  return (
                    idx,
                    try await Client.batch(config, key: key, pcm: segment, context: activeContext)
                  )
                }
              }
              while let (idx, piece) = try await group.next() {
                parts[idx] = piece
                text = parts.filter { !$0.isEmpty }.joined(separator: " ")
                if nextIndex < ranges.count {
                  let idx = nextIndex
                  let segment = upload[ranges[idx]]
                  nextIndex += 1
                  group.addTask {
                    try Task.checkCancellation()
                    return (
                      idx,
                      try await Client.batch(config, key: key, pcm: segment, context: activeContext)
                    )
                  }
                }
              }
            }
            raw = parts.joined(separator: " ")
          }
        }
      }
      // Batch words arrive with the result. A Live take marked its first partial earlier.
      if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        waterfall.markOnce(.firstText)
      }
      waterfall.mark(.transcriptionDone)
      try Task.checkCancellation()
      #if os(macOS)
        if destination != nil, raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          endEmptyShortcut()
          return
        }
      #endif
      original = raw
      text = raw
      draft = ""
      let postProcess = DictationPostProcess.resolve(
        options: config,
        translateRequested: translateOnFinish,
        target: translationTargetOverride)
      let requestedTranslation = translateOnFinish
      translateOnFinish = false
      translationTargetOverride = nil
      var translatedTarget: TranslationTarget?
      var rewrittenSelection: String?
      var selectedCommandFailed = false
      switch postProcess {
      case .translate(let target):
        incrementalCleaner?.cancel()
        guard flow.beginTranslation(id) else { return }
        activeTranslationTarget = target
        do {
          let editorKey = try prefetchedEditorKey?.get() ?? Vault.read(config.editorAccount)
          let translated = try await Client.translate(
            raw, to: target, options: config, key: editorKey, stream: true)
          try Task.checkCancellation()
          text = translated
          translatedTarget = target
          waterfall.mark(.postProcessDone)
        } catch {
          try Task.checkCancellation()
          notice = "Translation failed. Kept your transcript. " + error.localizedDescription
        }
      case .polish:
        #if os(macOS)
          let rawSelection = destination?.rawSelectedText
          let selectedCommandOptions: Options? =
            (destination != nil && MacAccess.selectedTextCommands)
            ? rawSelection.flatMap { selected in
              SelectedTextCommand.cleanupOptions(
                from: config,
                request: SelectedTextCommand.Request(
                  selectedText: selected, voiceCommand: raw, app: activeApp))
            }
            : nil
        #endif
        do {
          let editorKey = try prefetchedEditorKey?.get() ?? Vault.read(config.editorAccount)
          #if os(macOS)
            if let selected = rawSelection, let commandOptions = selectedCommandOptions {
              incrementalCleaner?.cancel()
              let rewritten = try await Client.polish(
                raw, options: commandOptions, key: editorKey, context: nil, app: nil,
                stream: true, softTimeout: Self.cleanupSoftTimeout(for: selected))
              try Task.checkCancellation()
              text = rewritten
              rewrittenSelection = selected
              waterfall.mark(.postProcessDone)
            } else {
              let edited = try await Self.polishWithIncremental(
                raw: raw, cleaner: incrementalCleaner, options: config, key: editorKey,
                context: activeContext, app: activeApp)
              try Task.checkCancellation()
              text = edited
              waterfall.mark(.postProcessDone)
            }
          #else
            let edited = try await Self.polishWithIncremental(
              raw: raw, cleaner: incrementalCleaner, options: config, key: editorKey,
              context: activeContext, app: activeApp)
            try Task.checkCancellation()
            text = edited
            waterfall.mark(.postProcessDone)
          #endif
        } catch {
          try Task.checkCancellation()
          #if os(macOS)
            if selectedCommandOptions != nil {
              selectedCommandFailed = true
              notice =
                "Rewrite failed. Your selected text was left unchanged. "
                + error.localizedDescription
            } else {
              notice = "Cleanup failed. Kept your transcript. " + error.localizedDescription
            }
          #else
            notice = "Cleanup failed. Kept your transcript. " + error.localizedDescription
          #endif
        }
      case .none:
        incrementalCleaner?.cancel()
        if requestedTranslation {
          notice = "Turn on translation in Settings to translate dictation."
        }
      }
      if rewrittenSelection == nil && !selectedCommandFailed {
        let transformed = try applyLocalTransforms(text, using: style)
        if !transformed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = transformed }
      }
      if let translatedTarget {
        translation = MacTranslationPair(original: raw, translated: text, target: translatedTarget)
      }
      #if os(macOS)
        // Keep the take busy while the destination processes the edit.
        if destination != nil, !flow.beginDelivery(id) { return }
        let delivery: Delivery?
        if selectedCommandFailed {
          delivery = destination != nil ? .review : nil
        } else if let rewrittenSelection {
          delivery = await destination?.replaceSelectedText(expected: rewrittenSelection, with: text)
        } else {
          delivery = await destination?.deliver(text)
        }
      #endif
      #if os(macOS)
        // Hide the strip before completion can flash "Cancelled" or "Inserted" on it,
        // unless a translated insertion keeps the strip open for the 4-second swap toast.
        let keepForSwap = translatedTarget != nil && translation != nil
        if !keepForSwap, delivery?.dismissesPanelImmediately == true,
          flow.id == id, flow.phase == .delivering
        {
          CapturePanel.finish(immediately: true)
        }
      #endif
      guard flow.complete(id) else { return }
      if !selectedCommandFailed { completedTakeCount += 1 }
      waterfall.mark(.delivered)
      let timings = waterfall.timings()
      lastTimings = timings
      Self.timingLog.notice("take \(timings.summary, privacy: .public)")
      activeTranslationTarget = nil
      stream = nil
      livePump = nil
      let archiveAudio = library.mode == .audio ? (retainOriginalPCM ? pcm : filtered) : Data()
      let presetLabel = presetName ?? style.selected(for: app?.bundleID)?.name
      let recordedDuration = seconds > 0 ? seconds : (pcm.count >= 32_000 ? pcm.count / 32_000 : nil)
      library.archiveInBackground(
        text: text, pcm: archiveAudio,
        durationSeconds: recordedDuration,
        routeName: config.route.dictationTitle,
        modelName: config.modelTitle,
        presetName: presetLabel
      ) { [weak self] in
        self?.notice = "Couldn’t save history. Your transcript is still here."
      }
      pcm.removeAll(keepingCapacity: false)
      filtered.removeAll(keepingCapacity: false)
      if copyOnFinish { copyText(text) }
      #if os(macOS)
        MacAccess.play("Tink")
        if let delivery {
          let deliveredTo = destination
          destination = nil
          if let pair = translation, translatedTarget != nil, let deliveredTo,
            delivery != .review
          {
            let insertedInField = delivery == .insert || delivery == .insertedAndCopied
            let swap = MacCursorSwap(pair: pair, insertedInField: insertedInField)
            cursorSwap = (target: deliveredTo, state: swap)
            shortcutResult = swap.toastStatus
            if !insertedInField {
              notice =
                delivery == .copiedUnconfirmed
                ? "Couldn’t confirm insertion. Copied to clipboard. Check the field before pressing ⌘V."
                : "Copied to clipboard. Press ⌘V to paste your dictation."
            }
            sendAfterFinish = false
            notifyState()
            CapturePanel.finish()
          } else {
            switch delivery {
            case .insert:
              shortcutResult = ""
              if sendAfterFinish, deliveredTo?.pressReturn() != true {
                notice = "Inserted, but couldn’t send Enter in the original app."
              }
            case .insertedAndCopied:
              shortcutResult = "Inserted and copied to clipboard"
              if sendAfterFinish, deliveredTo?.pressReturn() != true {
                notice = "Inserted, but couldn’t send Enter in the original app."
              }
            case .clipboard:
              shortcutResult = "Copied to clipboard · ⌘V to paste"
              notice = "Copied to clipboard. Press ⌘V to paste your dictation."
            case .copiedUnconfirmed:
              shortcutResult = "Copied to clipboard · Check before pasting"
              notice =
                "Couldn’t confirm insertion. Copied to clipboard. Check the field before pressing ⌘V."
            case .review:
              if selectedCommandFailed {
                shortcutResult = "Rewrite failed · Selection unchanged"
              } else {
                shortcutResult = "Copy from Yapperly"
                notice = "Couldn’t confirm delivery. Your transcript is here."
              }
            }
            sendAfterFinish = false
            if !delivery.dismissesPanelImmediately { CapturePanel.finish() }
          }
        }
        MacMemory.relievePressure()
      #else
        deliver(id)
      #endif
    } catch {
      streamingEncoder?.cancel()
      streamingEncoder = nil
      signalStartWaiters(for: id)
      guard flow.id == id else {
        if let pump = activePump { await pump.cancel() }
        return
      }
      // Drain queued audio even if the server rejected setup before the first write.
      if let capture {
        mic.stop()
        if let pump = activePump {
          do { for try await frame in capture { await pump.collectOnly(frame) } } catch {}
        } else {
          do { for try await frame in capture { _ = captured.consume(frame) } } catch {}
        }
      }
      let retryAudio: Data
      if let pump = activePump {
        retryAudio = await pump.audioSnapshot().uploadPCM
        await pump.cancel()
        if livePump === pump { livePump = nil }
        activePump = nil
      } else {
        if capturePending {
          pcm = captured.originalPCM
          filtered = captured.filteredPCM
        }
        retryAudio = filterPauses ? filtered : pcm
      }
      guard flow.id == id else { return }
      #if os(macOS)
        let reason = (error as? Problem)?.reason
        if destination != nil, flow.phase == .finishing, reason == .noSpeech,
          !hasPreview,
          config.route.isLive || retryAudio.count <= config.segmentSeconds * 32000
        {
          endEmptyShortcut()
          return
        }
        shortcutResult =
          reason == .finalTimeout && !hasPreview
          ? "No transcript received · Retry in Yapperly"
          : "Couldn’t finish. Open Yapperly."
      #endif
      cancel()
      if !retryAudio.isEmpty {
        let take = FailedTake(pcm: retryAudio, options: config)
        retrySettings = options
        failed = take
        let token = take.id
        Task { [weak self] in
          try? await Task.sleep(for: .seconds(300))
          if self?.failed?.id == token {
            self?.failed = nil
            #if os(macOS)
              MacMemory.relievePressure()
            #endif
          }
        }
      }
      #if os(iOS)
        if keyboard {
          try? Bridge.send(
            Handoff(
              id: id, action: .failed,
              text: failed == nil
                ? "Couldn’t record. Open Yapperly for details."
                : "Transcription failed. Open Yapperly to retry within five minutes."))
        }
      #endif
      refreshAccess()
      notice = error.localizedDescription
    }
  }

  #if os(iOS)
    private func checkKeyboardHandoff(_ id: UUID) -> Bool {
      guard keyboard, flow.id == id, flow.phase == .recording,
        let request = Bridge.read(), request.id == id else { return false }
      if request.action == .cancel {
        cancel()
        return true
      }
      if request.action == .stop {
        stop()
        return true
      }
      return false
    }
  #endif

  private func startClock(_ id: UUID) {
    #if os(iOS)
      handoffObserver = nil
      if keyboard {
        handoffObserver = Bridge.HandoffObserver { [weak self] in
          Task { @MainActor [weak self] in _ = self?.checkKeyboardHandoff(id) }
        }
      }
    #endif
    clock = Task {
      let start = ContinuousClock.now
      while flow.id == id && flow.phase == .recording && !Task.isCancelled {
        let elapsed = Int((ContinuousClock.now - start).components.seconds)
        if elapsed != seconds { seconds = elapsed }
        #if os(iOS)
          if checkKeyboardHandoff(id) { return }
        #endif
        if elapsed >= (keyboard ? 90 : 600) {
          stop()
          return
        }
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }

  func stop(sendAfter: Bool = false, translate: Bool = false, target: TranslationTarget? = nil) {
    guard flow.stop() else { return }
    sendAfterFinish = sendAfter
    if translate {
      translateOnFinish = true
      if let target { translationTargetOverride = target }
    }
    #if os(macOS)
      if destination != nil, meter.history.shouldDiscardShortcut(
        elapsed: ContinuousClock.now - shortcutStarted, hasPreview: hasPreview)
      {
        endEmptyShortcut()
        return
      }
    #endif
    meter.history.reset()
    notifyWaveform()
    #if os(iOS)
      handoffObserver = nil
      if let activity { Task { await ListeningActivityController.transcribing(activity) } }
      guard let id = flow.id else { return }
      background = UIApplication.shared.beginBackgroundTask { [weak self] in
        Task { @MainActor in self?.expireWork(id) }
      }
      if keyboard {
        Bridge.invalidatePreview(id)
        do { try Bridge.send(Handoff(id: id, action: .waiting)) }
        catch { notice = "Keyboard unavailable. Finish in Yapperly." }
      }
    #endif
    mic.stop()
    #if os(macOS)
      MacMediaDucker.shared.restoreIfDucked()
    #endif
    clock?.cancel()
  }

  func cancel() {
    transcriptTranslationID = UUID()
    translatingTranscript = false
    guard flow.canCancel else { return }
    sendAfterFinish = false
    translateOnFinish = false
    translationTargetOverride = nil
    activeTranslationTarget = nil
    #if os(macOS)
      cursorSwap = nil
      swappingCursor = false
    #endif
    #if os(macOS)
      let quietMini = destination != nil && MacAccess.panelStyle.isCompact
        && MiniStatus.result(shortcutResult).isEmpty
      if quietMini { CapturePanel.finish(immediately: true) }
    #endif
    let cancelledID = flow.id
    flow.cancel()
    signalStartWaiters(for: cancelledID)
    meter.history.reset()
    notifyWaveform()
    clock?.cancel()
    work?.cancel()
    if let livePump { Task { await livePump.cancel() } }
    livePump = nil
    if let stream { Task { await stream.close() } }
    stream = nil
    mic.stop()
    #if os(macOS)
      MacMediaDucker.shared.restoreIfDucked()
    #endif
    draft = ""
    #if os(iOS)
      handoffObserver = nil
      if keyboard { Bridge.clear() }
      endBackground()
    #else
      if destination != nil && !quietMini { CapturePanel.finish() }
      destination = nil
      MacMemory.relievePressure()
    #endif
  }

  /// Swaps between the translated wording and the spoken original without another request.
  func toggleTranslation() {
    guard var pair = translation, !busy, !translatingTranscript else { return }
    let next = pair.toggle()
    translation = pair
    text = next
  }

  #if os(macOS)
    func clearCursorSwap() {
      guard cursorSwap != nil else { return }
      cursorSwap = nil
      notifyState()
    }

    func swapCursorTranslation() {
      guard !busy, !swappingCursor, var current = cursorSwap else { return }
      let nextLabel = current.state.swapButtonTitle
      let replacement = current.state.pair.alternateText
      if current.state.insertedInField {
        swappingCursor = true
        Task { @MainActor [weak self] in
          guard let self else { return }
          defer { self.swappingCursor = false }
          guard !self.busy, var active = self.cursorSwap else { return }
          let replaced = await active.target.replaceInsertion(using: active.state)
          guard !self.busy, self.cursorSwap != nil else { return }
          if replaced {
            let next = active.state.applySwap(replacedInField: true)
            self.cursorSwap = active
            self.translation = active.state.pair
            self.text = next
            self.shortcutResult = active.state.toastStatus
            self.notifyState()
            CapturePanel.finish()
          } else {
            let copied = copyText(replacement)
            let next = active.state.applySwap(replacedInField: false)
            self.cursorSwap = nil
            self.translation = active.state.pair
            self.text = next
            self.shortcutResult =
              copied
              ? "Copied \(nextLabel) · ⌘V to paste"
              : "Couldn’t swap in field. Copy from Yapperly."
            self.notifyState()
            CapturePanel.finish()
          }
        }
      } else {
        let copied = copyText(replacement)
        let next = current.state.applySwap(replacedInField: false)
        if copied {
          cursorSwap = current
          shortcutResult = current.state.toastStatus
        } else {
          cursorSwap = nil
          shortcutResult = "Couldn’t copy \(nextLabel). Copy from Yapperly."
        }
        translation = current.state.pair
        text = next
        notifyState()
        CapturePanel.finish()
      }
    }
  #endif

  /// Translates the current transcript on demand using the saved text provider.
  func translateTranscript(to target: TranslationTarget? = nil) async {
    guard !busy, !translatingTranscript else { return }
    guard options.translate else {
      notice = "Turn on translation in Settings to translate transcripts."
      return
    }
    let source = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : original
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    let chosenTarget = target ?? options.translationTarget
    let jobID = UUID()
    transcriptTranslationID = jobID
    translatingTranscript = true
    notice = ""
    defer {
      if transcriptTranslationID == jobID { translatingTranscript = false }
    }
    do {
      let editorKey = try Vault.read(options.editorAccount)
      let translated = try await Client.translate(
        source, to: chosenTarget, options: options, key: editorKey)
      try Task.checkCancellation()
      guard transcriptTranslationID == jobID, !busy else { return }
      let corrected = try compiledRules(for: style.rules).apply(translated)
      let finalText =
        corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? translated : corrected
      if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { original = source }
      let pair = MacTranslationPair(original: source, translated: finalText, target: chosenTarget)
      translation = pair
      text = finalText
    } catch is CancellationError {
      return
    } catch {
      guard transcriptTranslationID == jobID, !busy else { return }
      notice = "Translation failed. Kept your transcript. " + error.localizedDescription
    }
  }

  /// Preserve queued audio when iOS ends the background execution window.
  /// Explicit user cancellation still clears the flow ID and is discarded.
  private func expireWork(_ id: UUID) {
    guard flow.canExpire(id) else { return }
    mic.stop()
    work?.cancel()
    if let livePump { Task { await livePump.cancel() } }
    livePump = nil
    if let stream { Task { await stream.close() } }
    stream = nil
  }

  #if os(iOS)
    private func deliver(_ id: UUID) {
      if keyboard {
        do {
          try Bridge.send(Handoff(id: id, action: .deliver, text: text))
          pendingDelivery = id
          Task {
            try? await Task.sleep(for: .seconds(119))
            if Bridge.read()?.id == id { Bridge.clear() }
          }
        } catch {
          notice = "Keyboard unavailable. Copy the result here."
          try? Bridge.send(
            Handoff(id: id, action: .failed, text: "Open Yapperly to copy your transcript."))
        }
      }
      endBackground()
    }

    private func endBackground() {
      if let activity {
        self.activity = nil
        Task { await ListeningActivityController.end(activity) }
      }
      if background != .invalid {
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
      }
    }
  #endif
  private static func polishWithIncremental(
    raw: String,
    cleaner: LiveIncrementalCleaner?,
    options: Options,
    key: String,
    context: CursorContext?,
    app: AppContext?
  ) async throws -> String {
    if let cleaner {
      switch await cleaner.finalize(finalRaw: raw) {
      case .tailOnly(let prefix, let tail):
        if tail.isEmpty { return prefix }
        let cleanedTail = try await Client.polish(
          tail, options: options, key: key, context: nil, app: nil,
          stream: true, softTimeout: Self.cleanupSoftTimeout(for: tail))
        return IncrementalCleanup.State.stitch(cleanedPrefix: prefix, cleanedTail: cleanedTail)
      case .fullPass(let full):
        return try await Client.polish(
          full, options: options, key: key, context: context, app: app,
          stream: true, softTimeout: Self.cleanupSoftTimeout(for: full))
      }
    }
    return try await Client.polish(
      raw, options: options, key: key, context: context, app: app,
      stream: true, softTimeout: Self.cleanupSoftTimeout(for: raw))
  }
}

@MainActor
private final class LiveIncrementalCleaner {
  private var state = IncrementalCleanup.State()
  private var tasks: [Task<Void, Never>] = []
  private let options: Options
  private let key: String

  init(options: Options, key: String) {
    self.options = options
    self.key = key
  }

  func ingest(_ committedText: String) {
    let pending = state.ingest(committedText: committedText)
    for work in pending {
      let opts = options
      let editorKey = key
      let task = Task { [weak self] in
        do {
          let cleaned = try await Client.polish(
            work.raw, options: opts, key: editorKey,
            stream: true, softTimeout: Recorder.cleanupSoftTimeout(for: work.raw))
          guard !Task.isCancelled else { return }
          await MainActor.run {
            self?.state.recordCleaned(cleaned, for: work.index)
          }
        } catch {
          // Leave segment nil so finalize falls back cleanly to fullPass.
        }
      }
      tasks.append(task)
    }
  }

  func cancel() {
    for task in tasks { task.cancel() }
    tasks.removeAll()
  }

  func finalize(finalRaw: String) async -> IncrementalCleanup.Finalization {
    let pending = tasks
    tasks.removeAll()
    if !pending.isEmpty {
      await withTaskCancellationHandler {
        await withTaskGroup(of: Bool.self) { group in
          group.addTask {
            for task in pending {
              if Task.isCancelled { break }
              await task.value
            }
            return true
          }
          group.addTask {
            try? await Task.sleep(for: .milliseconds(350))
            return false
          }
          let finishedInTime = await group.next() ?? false
          if !finishedInTime {
            for task in pending { task.cancel() }
          }
          group.cancelAll()
        }
      } onCancel: {
        for task in pending { task.cancel() }
      }
    }
    return state.finalize(finalRaw: finalRaw)
  }
}
