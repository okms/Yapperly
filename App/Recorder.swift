import Foundation
import Observation
#if os(iOS)
  import AVFoundation
  import ActivityKit
  import UIKit
#endif
import YapperCore

@MainActor @Observable
final class Recorder {
  static let shared = Recorder()
  private static let liveEndPadding = Data(repeating: 0, count: 12800)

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
  var failed: FailedTake? {
    didSet { notifyState() }
  }
  private var retrySettings: Options?
  private var pendingDelivery: UUID?
  private var copyOnFinish = false
  #if os(iOS)
    var activity: String?
    private var publishedSettings: Options?
  #endif

  func saveStyle(_ value: StudioStyle) throws {
    let value = try value.validated()
    let compiled = try WritingRules(value.rules)
    UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "studioStyle")
    cachedRulesSource = value.rules
    cachedRules = compiled
    style = value
    failed = nil
  }

  var options: Options = {
    guard let data = UserDefaults.standard.data(forKey: "options"),
      let saved = try? JSONDecoder().decode(Options.self, from: data)
    else { return Options() }
    return saved
  }() {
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
    #if os(macOS)
      // Avoid synchronous Keychain and AVCaptureDevice IPC on the launch path.
      let welcomeSeen = UserDefaults.standard.bool(forKey: "welcomeSeen")
      let savedOptions = UserDefaults.standard.data(forKey: "options") != nil
      if !welcomeSeen && !savedOptions {
        consent = Consent(hasKey: options.route.isLocal, microphone: .unknown)
        showingSetup = consent.showWelcome(previouslySeen: false, savedOptions: false)
      } else {
        let hasKey: Bool
        if options.route.isLocal {
          hasKey = true
        } else if let account = try? options.account, let cached = Vault.cachedContains(account) {
          hasKey = cached
        } else {
          hasKey = savedOptions
        }
        consent = Consent(hasKey: hasKey, microphone: AccessGuide.cachedLaunchMicrophone)
        showingSetup = false
      }
    #else
      refreshAccess()
      showingSetup = consent.showWelcome(
        previouslySeen: UserDefaults.standard.bool(forKey: "welcomeSeen"),
        savedOptions: UserDefaults.standard.data(forKey: "options") != nil)
    #endif
  }

  func refreshAccess() {
    let hasKey = options.route.isLocal || ((try? options.account).map(Vault.contains) ?? false)
    let microphone = AccessGuide.microphone
    #if os(iOS)
      Bridge.microphoneAllowed = microphone == .allowed
      if #available(iOS 26.0, *) {
        do {
          if !hasKey {
            if Bridge.hasPublishedKeyboard { try Bridge.clearProvider() }
            publishedSettings = nil
          } else if publishedSettings != options || Bridge.keyboardRoute == nil {
            try Bridge.publish(options.keyboardProfiles(key: Vault.read))
            publishedSettings = options
          }
        } catch {
          publishedSettings = nil
          try? Bridge.clearProvider()
          notice = "Keyboard setup unavailable. Unlock your phone and reopen Yapperly."
        }
      }
    #endif
    consent = Consent(hasKey: hasKey, microphone: microphone)
  }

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
      #if os(iOS)
        if oldValue != text, let pendingDelivery {
          Bridge.invalidateDelivery(pendingDelivery)
          self.pendingDelivery = nil
        }
      #endif
      if oldValue != text { notifyState() }
    }
  }
  var original = "" {
    didSet { if oldValue != original { notifyState() } }
  }
  var draft = "" {
    didSet { if oldValue != draft { notifyState() } }
  }
  var notice = "" {
    didSet { if oldValue != notice { notifyState() } }
  }
  private(set) var microphoneHistory = MicrophoneHistory() {
    didSet { notifyWaveform() }
  }
  var seconds = 0 {
    didSet { if oldValue != seconds { notifyState() } }
  }
  var busy: Bool { flow.phase != .idle }
  private let mic = Microphone()
  private var work: Task<Void, Never>?
  private var stream: (any LiveTransport)?
  private var clock: Task<Void, Never>?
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

  func save(_ value: Options) throws {
    let value = try value.forStorage()
    UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "options")
    if value != options { failed = nil }
    options = value
    refreshAccess()
  }

  func start(
    keyboard: Bool = false, copy: Bool = false, atCursor: Bool = false, refresh: Bool = true
  ) {
    guard !busy, !modal, !showingSetup, !showingExtras else { return }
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
    self.keyboard = keyboard
    copyOnFinish = copy
    failed = nil
    notice = ""
    var appID: String?
    #if os(macOS)
      destination = atCursor ? MacTarget() : nil
      if let destination {
        appID = destination.bundleID
        shortcutResult = "Cancelled"
        CapturePanel.show(self, on: destination.screen)
      }
    #endif
    let config = style.configured(options, for: appID)
    work = Task { await self.record(id, config, source: .microphone) }
  }

  private enum Source {
    case microphone, audio(Data), file(URL)
  }

  func importPCM(_ pcm: Data) { process(.audio(pcm), using: style.configured(options)) }
  func importFile(_ url: URL) { process(.file(url), using: style.configured(options)) }
  func retry() {
    guard let failed, options == retrySettings, failed.permits(failed.options) else {
      self.failed = nil
      notice = "The recording expired."
      return
    }
    process(.audio(failed.pcm), using: failed.options)
  }
  private func process(_ input: Source, using config: Options) {
    guard !busy, let id = try? flow.begin() else { return }
    keyboard = false
    copyOnFinish = false
    notice = ""
    failed = nil
    seconds = 0
    work = Task { await self.record(id, config, source: input) }
  }

  private func record(_ id: UUID, _ config: Options, source: Source) async {
    var current: (any LiveTransport)?
    var pcm = Data()
    var consumed = 0
    #if os(macOS)
      let filterPauses = destination != nil && !config.route.isLocal
    #else
      let filterPauses = false
    #endif
    let keepRawPCM = !filterPauses || library.mode == .audio
    var filter = PauseFilter()
    var filtered = Data()
    func collect(_ frame: Frame) -> Data {
      if keepRawPCM { pcm.append(frame.pcm) }
      guard filterPauses else { return frame.pcm }
      let audio = filter.consume(frame.pcm, rms: frame.level)
      filtered.append(audio)
      return audio
    }
    var capture: AsyncThrowingStream<Frame, Error>?
    if case .audio(let data) = source { pcm = data }
    do {
      try Task.checkCancellation()
      _ = try config.route.resolve(config.model)
      let speechAccount = config.route.isLocal ? nil : try config.account
      let key = try speechAccount.map { try Vault.read($0) } ?? ""
      guard config.route.isLocal || !key.isEmpty else {
        throw Problem("Add your API key in Settings to start.")
      }
      // Prefetch cleanup credential before recording finishes so release never stalls on Keychain.
      let prefetchedEditorKey: Result<String, Error>?
      if config.polish {
        let editorAccount = try? config.editorAccount
        if let editorAccount, editorAccount == speechAccount {
          prefetchedEditorKey = .success(key)
        } else {
          prefetchedEditorKey = Result { try Vault.read(config.editorAccount) }
        }
      } else {
        prefetchedEditorKey = nil
      }
      if config.route.isLocal {
        #if os(macOS)
          try await MacExtrasLoader.preflightSpeech(language: config.localLanguage)
        #else
          try await LocalSpeech.preflight(language: config.localLanguage)
        #endif
      }
      try Task.checkCancellation()
      switch source {
      case .microphone:
        let access = await AccessGuide.requestMicrophone()
        try Task.checkCancellation()
        if consent.microphone != access { refreshAccess() }
        guard access == .allowed else { throw Problem("Allow microphone access in Settings.") }
        // The tap queues samples while the Live service negotiates. Nothing is sent before setup.
        microphoneHistory.reset()
        // Meter at capture time, even while a Live handshake or network write is pending.
        capture = try mic.start { [weak self] rms in
          Task { @MainActor [weak self] in
            guard let self, flow.id == id, flow.phase == .recording else { return }
            microphoneHistory.append(rms: rms)
          }
        }
        guard flow.started(id) else { return }
        #if os(iOS)
          Bridge.clear()
          if keyboard { try Bridge.send(Handoff(id: id, action: .recording)) }
        #else
          shortcutStarted = .now
          MacAccess.play("Pop")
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
        guard flow.started(id), flow.stop() else { return }
        seconds = pcm.count / 32000
      }
      text = ""
      draft = ""
      original = ""
      func openLive() async throws {
        let socket = try Client.live(config.route, key: key)
        stream = socket
        current = socket
        try await socket.open(config) { [weak self] result in
          Task { @MainActor in
            guard let self, self.flow.id == id, self.original.isEmpty else { return }
            self.text = result.text
            self.draft = result.draft
            #if os(iOS)
              if self.keyboard && self.flow.phase == .recording {
                Bridge.preview(id, text: String((result.text + " " + result.draft).suffix(200)))
              }
            #endif
          }
        }
      }
      if config.route.isLive && !filterPauses { try await openLive() }
      if let capture {
        for try await frame in capture {
          try Task.checkCancellation()
          let audio = collect(frame)
          guard !audio.isEmpty else { continue }
          if config.route.isLive && current == nil { try await openLive() }
          try Task.checkCancellation()
          if let current { try await current.write(audio) }
        }
      } else if let current {
        while consumed < pcm.count {
          try Task.checkCancellation()
          let end = min(consumed + 6400, pcm.count)
          try await current.write(pcm.subdata(in: consumed..<end))
          consumed = end
        }
      }
      try Task.checkCancellation()
      guard flow.phase == .finishing else { throw Problem("Recording stopped unexpectedly.") }
      let upload = filterPauses ? filtered : pcm
      if filterPauses && upload.isEmpty { throw Problem("No speech detected.", reason: .noSpeech) }
      let raw: String
      if let current {
        try await current.write(Self.liveEndPadding)
        raw = try await current.finish()
        let closing = current
        Task { await closing.close() }
      } else {
        let terms = style.vocabulary.split(whereSeparator: \.isNewline).map(String.init)
        var parts = [String]()
        let ranges = AudioSegments.ranges(in: upload, seconds: config.route.isLocal ? 45 : 300)
        guard !ranges.isEmpty else { throw Problem("No audio captured.") }
        for range in ranges {
          try Task.checkCancellation()
          let segment = upload.subdata(in: range)
          if config.route.isLocal {
            #if os(macOS)
              parts.append(
                try await MacExtrasLoader.transcribeSpeech(
                  segment, language: config.localLanguage, terms: terms))
            #else
              parts.append(
                try await LocalSpeech.transcribe(
                  segment, language: config.localLanguage, terms: terms))
            #endif
          } else {
            parts.append(try await Client.batch(config, key: key, pcm: segment))
          }
          try Task.checkCancellation()
          if ranges.count > 1 { text = parts.joined(separator: " ") }
        }
        raw = parts.joined(separator: " ")
      }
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
      if config.polish {
        do {
          let editorKey = try prefetchedEditorKey?.get() ?? Vault.read(config.editorAccount)
          let edited = try await Client.polish(raw, options: config, key: editorKey)
          try Task.checkCancellation()
          text = edited
        } catch {
          try Task.checkCancellation()
          notice = "Cleanup failed. Kept your transcript. " + error.localizedDescription
        }
      }
      let corrected = try compiledRules(for: style.rules).apply(text)
      if !corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = corrected }
      #if os(macOS)
        // Keep the take busy while the destination processes the edit.
        if destination != nil, !flow.beginDelivery(id) { return }
        let delivery = await destination?.deliver(text)
      #endif
      guard flow.complete(id) else { return }
      stream = nil
      let archiveMode = library.mode
      if archiveMode != .off {
        let store = library.store
        let archiveText = text
        let archivePCM = pcm
        Task.detached(priority: .utility) {
          do {
            try store.save(archiveText, audio: archivePCM, mode: archiveMode)
          } catch {
            await MainActor.run { [weak self] in
              self?.notice = "Couldn’t save history. Your transcript is still here."
            }
          }
        }
      }
      if copyOnFinish { copyText(text) }
      #if os(macOS)
        MacAccess.play("Tink")
        if let delivery {
          destination = nil
          switch delivery {
          case .insert:
            shortcutResult = "Inserted"
          case .insertedAndCopied:
            shortcutResult = "Inserted and copied to clipboard"
          case .clipboard:
            shortcutResult = "Copied to clipboard · ⌘V to paste"
            notice = "Copied to clipboard. Press ⌘V to paste your dictation."
          case .copiedUnconfirmed:
            shortcutResult = "Copied to clipboard · Check before pasting"
            notice =
              "Couldn’t confirm insertion. Copied to clipboard. Check the field before pressing ⌘V."
          case .review:
            shortcutResult = "Copy from Yapperly"
            notice = "Couldn’t confirm delivery. Your transcript is here."
          }
          CapturePanel.finish()
        }
        MacMemory.relievePressure()
      #else
        deliver(id)
      #endif
    } catch {
      guard flow.id == id else { return }
      // Drain queued audio even if the server rejected setup before the first write.
      if let capture {
        mic.stop()
        do { for try await frame in capture { _ = collect(frame) } } catch {}
      }
      guard flow.id == id else { return }
      let retryAudio = filterPauses ? filtered : pcm
      #if os(macOS)
        let reason = (error as? Problem)?.reason
        if destination != nil, flow.phase == .finishing, reason == .noSpeech,
          !hasPreview,
          config.route.isLive || retryAudio.count <= (config.route.isLocal ? 45 : 300) * 32000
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

  private func startClock(_ id: UUID) {
    clock = Task {
      let start = Date()
      while flow.id == id && flow.phase == .recording && !Task.isCancelled {
        seconds = Int(Date().timeIntervalSince(start))
        #if os(iOS)
          if keyboard, let request = Bridge.read(), request.id == id {
            if request.action == .cancel {
              cancel()
              return
            }
            if request.action == .stop {
              stop()
              return
            }
          }
        #endif
        if seconds >= (keyboard ? 90 : 600) {
          stop()
          return
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
  }

  func stop() {
    guard flow.stop() else { return }
    #if os(macOS)
      if destination != nil,
        microphoneHistory.shouldDiscardShortcut(
          elapsed: ContinuousClock.now - shortcutStarted, hasPreview: hasPreview)
      {
        endEmptyShortcut()
        return
      }
    #endif
    microphoneHistory.reset()
    #if os(iOS)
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
    clock?.cancel()
  }

  func cancel() {
    guard flow.canCancel else { return }
    flow.cancel()
    microphoneHistory.reset()
    clock?.cancel()
    work?.cancel()
    if let stream { Task { await stream.close() } }
    stream = nil
    mic.stop()
    draft = ""
    #if os(iOS)
      if keyboard { Bridge.clear() }
      endBackground()
    #else
      if destination != nil { CapturePanel.finish() }
      destination = nil
      MacMemory.relievePressure()
    #endif
  }

  /// Preserve queued audio when iOS ends the background execution window.
  /// Explicit user cancellation still clears the flow ID and is discarded.
  private func expireWork(_ id: UUID) {
    guard flow.canExpire(id) else { return }
    mic.stop()
    work?.cancel()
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
}
