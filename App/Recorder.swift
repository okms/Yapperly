import AVFoundation
import SwiftUI
import YapperCore

@MainActor @Observable
final class Recorder {
  var options: Options = {
    guard let data = UserDefaults.standard.data(forKey: "options"),
      let saved = try? JSONDecoder().decode(Options.self, from: data)
    else { return Options() }
    return saved
  }()
  var showingSetup = false
  var showingExtras = false
  private(set) var consent = Consent(hasKey: false, microphone: .unknown)

  init() {
    refreshAccess()
    showingSetup = consent.showWelcome(
      previouslySeen: UserDefaults.standard.bool(forKey: "welcomeSeen"),
      savedOptions: UserDefaults.standard.data(forKey: "options") != nil)
  }

  func refreshAccess() {
    let hasKey = (try? options.account).map(Vault.contains) ?? false
    consent = Consent(hasKey: hasKey, microphone: AccessGuide.microphone)
  }

  func exitSetup() {
    UserDefaults.standard.set(true, forKey: "welcomeSeen")
    refreshAccess()
    showingSetup = false
  }

  var flow = Flow()
  var text = ""
  var original = ""
  var draft = ""
  var notice = ""
  var levels = Array(repeating: Float(0), count: 36)
  var seconds = 0
  var busy: Bool { flow.phase != .idle }
  private let mic = Microphone()
  private var work: Task<Void, Never>?
  private var stream: (any LiveTransport)?
  private var clock: Task<Void, Never>?
  private(set) var keyboard = false
  #if os(iOS)
    private var background = UIBackgroundTaskIdentifier.invalid
  #else
    var destination: MacTarget?
    var shortcutResult = ""
  #endif

  func save(_ value: Options) throws {
    let value = try value.forStorage()
    UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: "options")
    options = value
    refreshAccess()
  }

  func start(keyboard: Bool = false) {
    guard !busy, !showingSetup, !showingExtras else { return }
    refreshAccess()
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
    notice = ""
    #if os(macOS)
      if destination != nil {
        shortcutResult = "Cancelled"
        CapturePanel.show(self)
      }
    #endif
    work = Task { await self.record(id, options) }
  }

  private func record(_ id: UUID, _ config: Options) async {
    var current: (any LiveTransport)?
    do {
      _ = try config.route.resolve(config.model)
      let key = try Vault.read(config.account)
      guard !key.isEmpty else { throw Problem("Add your API key in Settings to start.") }
      try Task.checkCancellation()
      let access = await AccessGuide.requestMicrophone()
      try Task.checkCancellation()
      refreshAccess()
      guard access == .allowed else {
        cancel()
        return
      }
      if config.route.isLive {
        let socket = try Client.live(config.route, key: key)
        stream = socket
        current = socket
        try await socket.open(config) { [weak self] result in
          Task { @MainActor in
            guard let self, self.flow.id == id else { return }
            self.text = result.text
            self.draft = result.draft
          }
        }
      }
      try Task.checkCancellation()
      guard flow.started(id) else { return }
      #if os(iOS)
        Bridge.clear()
        if keyboard { try Bridge.send(Handoff(id: id, action: .recording)) }
      #endif
      let frames = try mic.start()
      text = ""
      draft = ""
      original = ""
      seconds = 0
      startClock(id)
      var pcm = Data()
      for try await frame in frames {
        try Task.checkCancellation()
        levels.removeFirst()
        levels.append(min(1, sqrt(frame.level) * 2.4))
        if let current { try await current.write(frame.pcm) } else { pcm.append(frame.pcm) }
      }
      try Task.checkCancellation()
      guard flow.phase == .finishing else { throw Problem("Recording stopped unexpectedly.") }
      let raw: String
      if let current {
        try await current.write(Data(repeating: 0, count: 12800))
        raw = try await current.finish()
        await current.close()
      } else {
        raw = try await Client.batch(config, key: key, pcm: pcm)
      }
      try Task.checkCancellation()
      original = raw
      text = raw
      draft = ""
      if config.polish {
        do {
          let edited = try await Client.polish(
            raw, options: config, key: Vault.read(config.editorAccount))
          try Task.checkCancellation()
          text = edited
        } catch {
          try Task.checkCancellation()
          notice = "Cleanup failed. Kept your transcript. " + error.localizedDescription
        }
      }
      guard flow.complete(id) else { return }
      stream = nil
      deliver(id)
    } catch {
      await current?.close()
      guard flow.id == id else { return }
      #if os(macOS)
        shortcutResult =
          error is Problem ? error.localizedDescription : "Couldn’t finish. Open Yapperly."
      #endif
      cancel()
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
    #if os(iOS)
      background = UIApplication.shared.beginBackgroundTask { [weak self] in
        Task { @MainActor in self?.cancel() }
      }
      if keyboard, let id = flow.id { try? Bridge.send(Handoff(id: id, action: .waiting)) }
    #endif
    mic.stop()
    clock?.cancel()
  }

  func cancel() {
    flow.cancel()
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
    #endif
  }

  private func deliver(_ id: UUID) {
    #if os(iOS)
      if keyboard {
        do {
          try Bridge.send(Handoff(id: id, action: .deliver, text: text))
          Task {
            try? await Task.sleep(for: .seconds(119))
            if Bridge.read()?.id == id { Bridge.clear() }
          }
        } catch { notice = "Keyboard unavailable. Copy the result here." }
      }
      endBackground()
    #else
      if let destination {
        self.destination = nil
        switch destination.deliver(text) {
        case .insert: shortcutResult = "Inserted"
        case .clipboard:
          copyText(text)
          shortcutResult = "Copied to clipboard"
          notice = "Couldn’t insert at the cursor. Copied to clipboard."
        case .review:
          shortcutResult = "Review in Yapperly"
          notice = "The field changed or is protected. Review and copy the text here."
        }
        CapturePanel.finish()
      }
    #endif
  }
  #if os(iOS)
    private func endBackground() {
      if background != .invalid {
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
      }
    }
  #endif
}
