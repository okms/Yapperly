import UIKit
import YapperCore

@MainActor final class KeyboardController: UIInputViewController {
  private let action = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private let status = UILabel()
  private var poll: Task<Void, Never>?
  private var work: Task<Void, Never>?
  private var stopCapture: (() -> Void)?
  private var take = KeyboardTake()
  private var current: Handoff?
  private var message: String?
  private var locale = Locale.current
  private var deadline: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    let globe = UIButton(type: .system)
    globe.setImage(UIImage(systemName: "globe"), for: .normal)
    globe.accessibilityLabel = "Switch keyboard"
    globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.addTarget(self, action: #selector(discard), for: .touchUpInside)
    status.textAlignment = .center
    status.numberOfLines = 2
    status.font = .preferredFont(forTextStyle: .footnote)
    status.adjustsFontForContentSizeCategory = true
    status.adjustsFontSizeToFitWidth = true
    status.minimumScaleFactor = 0.75
    let header = UIStackView(arrangedSubviews: [globe, status, cancel])
    for button in [globe, cancel] { button.widthAnchor.constraint(equalToConstant: 44).isActive = true }
    action.addTarget(self, action: #selector(tap), for: .touchUpInside)
    action.accessibilityIdentifier = "voiceAction"
    let stack = UIStackView(arrangedSubviews: [header, action])
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    let height = view.heightAnchor.constraint(equalToConstant: 164)
    height.priority = .defaultHigh
    NSLayoutConstraint.activate([
      height, stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
      header.heightAnchor.constraint(equalToConstant: 46)
    ])
    refresh()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if hasFullAccess { message = Bridge.keyboardNotice?.errorDescription }
    poll?.cancel()
    poll = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        try? await Task.sleep(for: .milliseconds(300))
      }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    poll?.cancel()
    if take.id != nil { reset(hasFullAccess ? Bridge.keyboardNotice : nil) }
    current = nil
    status.text = nil
    super.viewWillDisappear(animated)
  }

  private func show(_ title: String, _ symbol: String, _ detail: String,
                    enabled: Bool = true, cancellable: Bool = false) {
    status.text = detail
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.alpha = cancellable ? 1 : 0
    cancel.isEnabled = cancellable
    action.isEnabled = enabled
    if action.configuration?.title == title { return }
    var config = UIButton.Configuration.filled()
    config.title = title
    config.image = UIImage(systemName: symbol)
    config.imagePadding = 12
    config.cornerStyle = .large
    config.buttonSize = .large
    config.baseBackgroundColor = cancellable ? .systemRed : .systemIndigo
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 26)
    action.configuration = config
  }

  private func refresh() {
    let access = hasFullAccess
    current = access ? Bridge.read() : nil
    if take.id != nil && (!access || take.document != textDocumentProxy.documentIdentifier || current != nil) {
      reset(.destination)
    }
    guard access else {
      show("Dictate", "mic.fill", "Turn on Allow Full Access for Yapperly in Settings.", enabled: false)
      return
    }
    switch take.phase {
    case .starting:
      show("Starting…", "mic", "Wait for the microphone", enabled: false, cancellable: true)
      return
    case .listening:
      show("Finish and insert", "stop.fill",
        String(format: "Listening · %d:%02d", take.seconds / 60, take.seconds % 60), cancellable: true)
      return
    case .transcribing:
      show("Transcribing…", "waveform", "On this device", enabled: false, cancellable: true)
      return
    case .idle: break
    }
    if let job = current {
      switch job.action {
      case .recording:
        show("Finish", "stop.fill", Bridge.readPreview(job.id) ?? "Listening in Yapperly", cancellable: true)
      case .stop, .waiting, .cancel:
        show("Please wait", "waveform", job.action == .cancel ? "Cancelling…" : "Finishing…", enabled: false)
      case .deliver:
        show("Insert", "text.cursor", job.text, cancellable: true)
      case .failed:
        show("Dismiss", "xmark", job.text)
      }
    } else if #available(iOS 26.0, *) {
      let language = Locale.current.localizedString(forIdentifier: Bridge.keyboardLocale.identifier)
      show(message == nil ? "Dictate" : "Try again", "mic.fill",
        message ?? "On-device · " + (language ?? Bridge.keyboardLocale.identifier))
      if message != nil {
        cancel.alpha = 1
        cancel.isEnabled = true
        cancel.accessibilityLabel = "Dismiss keyboard status"
      }
    } else {
      show("Dictate", "mic.fill", "Run Toggle Yapperly Dictation in Shortcuts or start in Yapperly.", enabled: false)
    }
  }

  @objc private func tap() {
    guard hasFullAccess else { refresh(); return }
    if let id = take.id {
      if #available(iOS 26.0, *), take.phase == .listening { finish(id) }
      return
    }
    if let job = current {
      guard let fresh = Bridge.read(), fresh.id == job.id, fresh.action == job.action else { refresh(); return }
      switch job.action {
      case .recording: send(.stop, job.id)
      case .deliver:
        if let delivery = Bridge.claimDelivery(job.id) { insert(delivery.text) }
      case .failed: Bridge.clear()
      default: break
      }
    } else if #available(iOS 26.0, *) {
      start()
    }
    refresh()
  }

  private func insert(_ text: String) {
    textDocumentProxy.insertText(KeyboardText.dictation(text, before: textDocumentProxy.documentContextBeforeInput))
  }

  private func send(_ command: Handoff.Action, _ id: UUID) {
    do { try Bridge.send(Handoff(id: id, action: command)) }
    catch { status.text = "Try again or finish in Yapperly." }
  }

  @objc private func discard() {
    if take.id != nil || current == nil { reset() }
    else if let job = current, let fresh = Bridge.read(), fresh.id == job.id, fresh.action == job.action {
      if job.action == .recording { send(.cancel, job.id) }
      if job.action == .deliver { Bridge.invalidateDelivery(job.id) }
    }
    refresh()
  }

  private func reset(_ reason: KeyboardNotice? = nil) {
    take.cancel()
    deadline?.cancel()
    work?.cancel()
    work = nil
    stopCapture?()
    stopCapture = nil
    if hasFullAccess { Bridge.keyboardNotice = reason }
    message = reason?.errorDescription
  }

  @available(iOS 26.0, *)
  private func start() {
    message = nil
    locale = Bridge.keyboardLocale
    do {
      let id = try take.start(document: textDocumentProxy.documentIdentifier,
        fullAccess: hasFullAccess, hostBusy: Bridge.read() != nil)
      Bridge.keyboardNotice = .checkingLanguage
      work = Task { [weak self, locale] in
        do {
          try await KeyboardSpeech.check(locale: locale)
          guard let self, take.id == id, hasFullAccess else { return }
          Bridge.keyboardNotice = .openingMicrophone
          let capture = VoiceCapture()
          stopCapture = { capture.stop() }
          capture.start(in: view, onFrame: { [weak self] frame in
            guard let self, self.take.id == id else { return }
            do {
              let first = self.take.phase == .starting
              try self.take.append(frame, id: id)
              if first {
                Bridge.keyboardNotice = .listening
                self.refresh()
                guard self.take.id == id else { return }
                self.deadline = Task { [weak self] in
                  do { try await Task.sleep(for: .seconds(600)) } catch { return }
                  self?.finish(id)
                }
              }
              if self.take.atLimit { self.finish(id) }
            } catch { self.reset(.audio) }
          }, onFailure: { [weak self] reason in
            if self?.take.id == id { self?.reset(reason) }
          })
        } catch {
          if self?.take.id == id { self?.reset(error as? KeyboardNotice ?? .recognition) }
        }
      }
    } catch { reset(.destination) }
  }

  @available(iOS 26.0, *)
  private func finish(_ id: UUID) {
    guard take.id == id, take.phase == .listening else { return }
    deadline?.cancel()
    stopCapture?()
    stopCapture = nil
    do {
      let pcm = try take.finish(id: id)
      Bridge.keyboardNotice = .transcribing
      refresh()
      guard take.id == id else { return }
      work = Task { [weak self, locale] in
        do {
          let text = try await KeyboardSpeech.transcribe(pcm, locale: locale)
          guard let self, take.id == id else { return }
          refresh()
          guard let result = take.complete(text, id: id, document: textDocumentProxy.documentIdentifier)
          else { return }
          Bridge.keyboardNotice = nil
          insert(result)
          refresh()
        } catch {
          if self?.take.id == id { self?.reset(error as? KeyboardNotice ?? .recognition) }
        }
      }
    } catch { reset(.audio) }
  }
}
