import UIKit
import YapperCore

@MainActor final class KeyboardController: UIInputViewController {
  private static let previewHeight: CGFloat = 64
  private let action = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private let status = UILabel()
  private lazy var listeningStatusHeight: NSLayoutConstraint = {
    let constraint = status.heightAnchor.constraint(equalToConstant: Self.previewHeight)
    constraint.priority = .defaultHigh
    return constraint
  }()
  private var preview: UITextView?
  private let meter = KeyboardWaveform()
  private let body = UIStackView()
  private let model = UIButton(type: .system)
  private var choicesView: UIScrollView?
  private var rows: UIStackView?
  private var isPickerVisible: Bool { choicesView?.isHidden == false }
  private var pickerRevision: UUID?
  private var displayedRevision: UUID?
  private var handoffObserver: Bridge.HandoffObserver?
  private var poll: Task<Void, Never>?
  private var fastPolling = false
  private var work: Task<Void, Never>?
  private var stopCapture: (() -> Void)?
  private var take = KeyboardTake()
  private var batchFilter = PauseFilter()
  private var current: Handoff?
  private var message: String?
  private var provider: KeyboardProvider?
  private var captureContext: DictationContext?
  private var revision: UUID?
  private var liveInput: AsyncThrowingStream<Data, Error>.Continuation?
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
    model.accessibilityIdentifier = "keyboardModel"
    model.addTarget(self, action: #selector(toggleChoices), for: .touchUpInside)
    model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let header = UIStackView(arrangedSubviews: [globe, model, cancel])
    for button in [globe, cancel] { button.widthAnchor.constraint(equalToConstant: 44).isActive = true }
    action.addTarget(self, action: #selector(tap), for: .touchUpInside)
    action.accessibilityIdentifier = "voiceAction"
    body.axis = .vertical
    body.spacing = 6
    body.addArrangedSubview(status)
    meter.isHidden = true
    meter.isOpaque = false
    meter.isUserInteractionEnabled = false
    meter.accessibilityIdentifier = "inputWaveform"
    body.addArrangedSubview(meter)
    body.addArrangedSubview(action)
    let stack = UIStackView(arrangedSubviews: [header, body])
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    let meterHeight = meter.heightAnchor.constraint(equalToConstant: 28)
    meterHeight.priority = UILayoutPriority(999)
    meterHeight.isActive = true
    let height = view.heightAnchor.constraint(equalToConstant: 240)
    height.priority = .defaultHigh
    NSLayoutConstraint.activate([
      height, stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
      header.heightAnchor.constraint(equalToConstant: 46),
      action.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
    ])
  }

  private func ensurePreview() -> UITextView {
    if let preview { return preview }
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = false
    view.isUserInteractionEnabled = false
    view.autocorrectionType = .no
    view.spellCheckingType = .no
    view.smartQuotesType = .no
    view.smartDashesType = .no
    if #available(iOS 18.0, *) {
      view.writingToolsBehavior = .none
    }
    view.backgroundColor = .clear
    view.textColor = .label
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.textContainerInset = .zero
    view.accessibilityIdentifier = "livePreview"
    view.accessibilityLabel = "Live transcription"
    view.isHidden = true
    body.insertArrangedSubview(view, at: 1)
    let previewHeight = view.heightAnchor.constraint(equalToConstant: Self.previewHeight)
    previewHeight.priority = .defaultHigh
    previewHeight.isActive = true
    preview = view
    return view
  }

  private func ensureChoicesView() -> (UIScrollView, UIStackView) {
    if let choicesView, let rows { return (choicesView, rows) }
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.isHidden = true
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 5
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    view.addSubview(scroll)
    let content = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: body.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
      stack.topAnchor.constraint(equalTo: content.topAnchor),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
    ])
    choicesView = scroll
    rows = stack
    return (scroll, stack)
  }

  private func displayPreview(_ text: String) {
    if text.isEmpty {
      if let preview {
        if !preview.isHidden { preview.isHidden = true }
        if !preview.text.isEmpty {
          preview.text = ""
          preview.accessibilityValue = ""
        }
      }
      if status.isHidden { status.isHidden = false }
      return
    }
    let preview = ensurePreview()
    if preview.isHidden { preview.isHidden = false }
    if !status.isHidden { status.isHidden = true }
    guard preview.text != text else { return }
    preview.text = text
    preview.accessibilityValue = text
    preview.layoutIfNeeded()
    let offset = max(0, preview.contentSize.height - preview.bounds.height)
    preview.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
  }

  private func setPickerVisible(_ visible: Bool) {
    guard visible || choicesView != nil || body.alpha != 1 else {
      pickerRevision = nil
      return
    }
    if visible {
      ensureChoicesView().0.isHidden = false
    } else {
      choicesView?.isHidden = true
    }
    body.alpha = visible ? 0 : 1
    body.accessibilityElementsHidden = visible
    body.isUserInteractionEnabled = !visible
    if !visible { pickerRevision = nil }
  }

  private func updateModel(_ choice: KeyboardChoice?, canSwitch: Bool) {
    if pickerRevision != nil && (!canSwitch || pickerRevision != displayedRevision) { setPickerVisible(false) }
    let pickerOpen = isPickerVisible
    let title = choice.map { Self.mode($0.route) } ?? "Yapperly"
    let symbol = canSwitch ? (pickerOpen ? "chevron.up" : "chevron.down") : nil
    let subtitle = choice?.model
    if model.configuration?.title == title, model.configuration?.subtitle == subtitle,
      model.isUserInteractionEnabled == canSwitch, model.isSelected == pickerOpen { return }
    var config = UIButton.Configuration.plain()
    config.title = title
    config.subtitle = subtitle
    config.titleAlignment = .center
    config.baseForegroundColor = choice?.route.isLive == true ? .systemIndigo : .label
    config.image = symbol.flatMap { UIImage(systemName: $0) }
    config.imagePlacement = .trailing
    config.imagePadding = 7
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
    config.contentInsets = .zero
    model.configuration = config
    model.isUserInteractionEnabled = canSwitch
    model.isSelected = pickerOpen
    model.accessibilityTraits = canSwitch ? .button : .staticText
    model.accessibilityHint = canSwitch ? "Choose a keyboard model" : nil
    model.titleLabel?.lineBreakMode = .byTruncatingTail
    model.subtitleLabel?.lineBreakMode = .byTruncatingMiddle
  }

  private static func mode(_ route: Route) -> String {
    if route.isLocal { return "On-device" }
    return route.provider + (route.isLive ? " · Live" : " · Batch")
  }

  @objc private func toggleChoices() {
    guard !isPickerVisible else {
      setPickerVisible(false)
      refresh()
      return
    }
    guard hasFullAccess, take.id == nil, Bridge.read() == nil,
      let menu = Bridge.keyboardMenu, displayedRevision == menu.revision else { refresh(); return }
    let revision = menu.revision
    let choices = menu.choices
    guard choices.count > 1 else { refresh(); return }
    let (choicesView, rows) = ensureChoicesView()
    pickerRevision = revision
    for row in rows.arrangedSubviews { row.removeFromSuperview() }
    for choice in choices {
      var config = UIButton.Configuration.gray()
      config.title = Self.mode(choice.route)
      config.subtitle = choice.model
      config.image = UIImage(systemName: choice.route == menu.route ? "checkmark.circle.fill" : "circle")
      config.imagePadding = 10
      config.titleAlignment = .leading
      let row = UIButton(configuration: config)
      row.addAction(UIAction { [weak self] _ in
        guard let self, self.pickerRevision == revision else { return }
        self.setPickerVisible(false)
        guard self.hasFullAccess, self.take.id == nil, Bridge.read() == nil else { self.refresh(); return }
        do {
          try Bridge.selectKeyboard(choice.route, revision: revision)
          self.message = nil
        } catch { self.message = KeyboardNotice.setup.errorDescription }
        self.refresh()
      }, for: .touchUpInside)
      row.contentHorizontalAlignment = .leading
      row.accessibilityIdentifier = "keyboardModel." + choice.route.rawValue
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
      rows.addArrangedSubview(row)
    }
    choicesView.setContentOffset(.zero, animated: false)
    setPickerVisible(true)
    refresh()
  }

  private func startPoll() {
    poll?.cancel()
    fastPolling = current != nil || take.id != nil
    poll = Task { [weak self] in
      while !Task.isCancelled {
        let active = self.map { $0.current != nil || $0.take.id != nil } ?? false
        self?.fastPolling = active
        try? await Task.sleep(for: .milliseconds(active ? 400 : 1500))
        guard !Task.isCancelled else { break }
        self?.refresh()
      }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if hasFullAccess { message = Bridge.keyboardNotice?.errorDescription }
    handoffObserver = Bridge.HandoffObserver { [weak self] in
      guard let self else { return }
      Task { @MainActor in
        self.refresh()
      }
    }
    refresh()
    startPoll()
  }

  override func viewWillDisappear(_ animated: Bool) {
    poll?.cancel()
    poll = nil
    fastPolling = false
    handoffObserver = nil
    if take.id != nil { reset(hasFullAccess ? Bridge.keyboardNotice : nil) }
    current = nil
    setPickerVisible(false)
    status.text = nil
    displayPreview("")
    super.viewWillDisappear(animated)
  }

  private func show(_ title: String, _ symbol: String, _ detail: String,
                    enabled: Bool = true, cancellable: Bool = false, dismissible: Bool = false) {
    if status.text != detail { status.text = detail }
    let showCancel = cancellable || dismissible
    let cancelLabel = dismissible ? "Dismiss keyboard status" : "Cancel dictation"
    if cancel.accessibilityLabel != cancelLabel { cancel.accessibilityLabel = cancelLabel }
    let cancelAlpha: CGFloat = showCancel ? 1 : 0
    if cancel.alpha != cancelAlpha { cancel.alpha = cancelAlpha }
    if cancel.isEnabled != showCancel { cancel.isEnabled = showCancel }
    if action.isEnabled != enabled { action.isEnabled = enabled }
    let timer = take.phase == .listening ? String(format: "%d:%02d", take.seconds / 60, take.seconds % 60) : nil
    if var currentConfig = action.configuration, currentConfig.title == title {
      if currentConfig.subtitle == timer { return }
      currentConfig.subtitle = timer
      action.configuration = currentConfig
      return
    }
    var config = UIButton.Configuration.filled()
    config.title = title
    config.subtitle = timer
    config.titleAlignment = .center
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
    let menu = access && current == nil ? Bridge.keyboardMenu : nil
    displayedRevision = menu?.revision
    if take.id != nil && (!access || revision != displayedRevision
      || take.document != textDocumentProxy.documentIdentifier || current != nil) {
      reset(.destination)
    }
    let active = current != nil || take.id != nil
    if active && !fastPolling && poll != nil { startPoll() }
    let choices = menu?.choices ?? []
    let selected = provider?.choice ?? choices.first { $0.route == menu?.route }
    let route = selected?.route
    updateModel(selected, canSwitch: take.id == nil && choices.count > 1)
    let needsListeningHeight = take.phase == .listening && route?.isLive == true
    if listeningStatusHeight.isActive != needsListeningHeight {
      listeningStatusHeight.isActive = needsListeningHeight
    }
    displayPreview(take.previewText)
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
        route?.isLive == true ? "Listening · Waiting for live text…" : "Listening", cancellable: true)
      return
    case .transcribing:
      show("Transcribing…", "waveform", provider?.options.route.provider ?? "Transcribing", enabled: false, cancellable: true)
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
      let detail = route.map { route in
        route.isLocal ? "Transcribes on this device" : (route.isLive ? "Streams as you speak" : "Sends when you finish")
      }
      show(message == nil ? "Dictate" : "Try again", "mic.fill",
        message ?? detail ?? "Open Yapperly to set up your provider.",
        dismissible: message != nil)
    } else {
      show("Dictate", "mic.fill", "Run Toggle Yapperly Dictation in Shortcuts or start in Yapperly.", enabled: false)
    }
  }

  @objc private func tap() {
    guard hasFullAccess, !isPickerVisible else { refresh(); return }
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
    batchFilter = PauseFilter()
    meter.clear()
    displayPreview("")
    deadline?.cancel()
    deadline = nil
    work?.cancel()
    work = nil
    liveInput?.finish(throwing: CancellationError())
    liveInput = nil
    provider = nil
    captureContext = nil
    stopCapture?()
    stopCapture = nil
    if hasFullAccess { Bridge.keyboardNotice = reason }
    message = reason?.errorDescription
  }

  @available(iOS 26.0, *)
  private func startCapture(id: UUID) {
    guard take.id == id, hasFullAccess else { return }
    Bridge.keyboardNotice = .openingMicrophone
    let capture = VoiceCapture()
    stopCapture = { capture.stop() }
    capture.start(in: view, onFrame: { [weak self] frame in
      self?.receive(frame, id: id)
    }, onFailure: { [weak self] reason in
      if self?.take.id == id {
        self?.reset(reason)
        self?.refresh()
      }
    })
  }

  @available(iOS 26.0, *)
  private func startLiveStream(
    _ provider: KeyboardProvider, id: UUID, context: DictationContext?
  ) {
    let (frames, sink) = AsyncThrowingStream<Data, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(256))
    liveInput = sink
    work = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let socket = try Client.live(provider.options.route, key: provider.key)
        let (updates, updateSink) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listener = Task { [weak self] in
          for await transcript in updates {
            guard let self, !Task.isCancelled, self.take.id == id else { return }
            self.take.preview(transcript, id: id)
            self.displayPreview(self.take.previewText)
          }
        }
        defer {
          updateSink.finish()
          listener.cancel()
        }
        let result = try await provider.stream(frames, using: socket, context: context) { update in
          updateSink.yield(update)
        }
        self?.deliver(result, id: id)
      } catch {
        if self?.take.id == id {
          self?.reset(error as? KeyboardNotice ?? .providerFailed)
          self?.refresh()
        }
      }
    }
  }

  private static func isSensitiveContentType(_ type: UITextContentType?) -> Bool {
    guard let type else { return false }
    switch type {
    case .password, .newPassword, .oneTimeCode, .creditCardNumber,
      .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear,
      .creditCardSecurityCode, .creditCardType, .creditCardName:
      return true
    default:
      return false
    }
  }

  @available(iOS 26.0, *)
  private func start() {
    message = nil
    batchFilter = PauseFilter()
    do {
      let revision = displayedRevision
      let selected = try Bridge.keyboardProvider()
      guard let revision, revision == Bridge.keyboardRevision else { throw KeyboardNotice.setup }
      self.revision = revision
      let id = try take.start(document: textDocumentProxy.documentIdentifier,
        fullAccess: hasFullAccess, hostBusy: Bridge.read() != nil, streaming: selected.options.route.isLive)
      provider = selected
      let context: DictationContext?
      if selected.options.shouldSendSpeechContextHint {
        let isSecure =
          (textDocumentProxy.isSecureTextEntry == true)
          || Self.isSensitiveContentType(textDocumentProxy.textContentType)
        let captured = DictationContext.fromKeyboard(
          before: textDocumentProxy.documentContextBeforeInput,
          after: textDocumentProxy.documentContextAfterInput,
          isSecure: isSecure)
        context = captured.isEmpty ? nil : captured
      } else {
        context = nil
      }
      captureContext = context
      if selected.requiresSpeechAssets {
        work = Task { [weak self] in
          do {
            Bridge.keyboardNotice = .checkingLanguage
            try await KeyboardSpeech.check(locale: Self.locale(selected))
            self?.startCapture(id: id)
          } catch {
            if self?.take.id == id {
              self?.reset(error as? KeyboardNotice ?? .recognition)
              self?.refresh()
            }
          }
        }
      } else {
        if selected.options.route.isLive {
          startLiveStream(selected, id: id, context: context)
        }
        startCapture(id: id)
      }
    } catch { reset(error as? KeyboardNotice ?? .destination) }
  }

  private static func locale(_ provider: KeyboardProvider) -> Locale {
    provider.options.languageChoices.first.map { Locale(identifier: $0) } ?? .current
  }

  @available(iOS 26.0, *)
  private func receive(_ frame: Data, id: UUID) {
    guard take.id == id, let provider, take.phase != .transcribing else { return }
    do {
      let first = take.phase == .starting
      let level = MicrophoneHistory.rms(frame)
      let filtered: Data? = (!provider.options.route.isLive && !provider.requiresSpeechAssets)
        ? batchFilter.consume(frame, rms: level)
        : nil
      try take.append(frame, id: id, filtered: filtered)
      meter.receive(rms: level)
      if first {
        refresh()
        guard take.id == id else { return }
        Bridge.keyboardNotice = .listening
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(600)) } catch { return }
          self?.finish(id)
        }
      }
      if let liveInput, case .dropped = liveInput.yield(frame) {
        reset(.providerFailed)
        refresh()
        return
      }
      if take.atLimit { finish(id) }
    } catch {
      reset(.audio)
      refresh()
    }
  }

  @available(iOS 26.0, *)
  private func finish(_ id: UUID) {
    guard take.id == id, take.phase == .listening, let provider else { return }
    deadline?.cancel()
    deadline = nil
    batchFilter = PauseFilter()
    meter.clear()
    stopCapture?()
    stopCapture = nil
    do {
      let pcm = try take.finish(id: id)
      if let liveInput {
        refresh()
        guard take.id == id else { return }
        Bridge.keyboardNotice = .transcribing
        liveInput.finish()
        self.liveInput = nil
        return
      }
      if !provider.options.route.isLive && !provider.requiresSpeechAssets && pcm.isEmpty {
        reset(.noSpeech)
        refresh()
        return
      }
      refresh()
      guard take.id == id else { return }
      Bridge.keyboardNotice = .transcribing
      let context = captureContext
      captureContext = nil
      work = Task { [weak self] in
        do {
          let text: String
          if provider.requiresSpeechAssets {
            text = try await KeyboardSpeech.transcribe(pcm, locale: Self.locale(provider))
          } else {
            text = try await provider.batch(pcm, trimSilence: false, context: context)
          }
          self?.deliver(text, id: id)
        } catch {
          let fallback: KeyboardNotice = provider.requiresSpeechAssets ? .recognition : .providerFailed
          if self?.take.id == id {
            self?.reset(error as? KeyboardNotice ?? fallback)
            self?.refresh()
          }
        }
      }
    } catch {
      reset(.audio)
      refresh()
    }
  }

  private func deliver(_ text: String, id: UUID) {
    guard take.id == id else { return }
    refresh()
    guard take.id == id else { return }
    guard let result = take.complete(text, id: id, document: textDocumentProxy.documentIdentifier)
    else {
      reset(.noSpeech)
      refresh()
      return
    }
    batchFilter = PauseFilter()
    provider = nil
    captureContext = nil
    work = nil
    Bridge.keyboardNotice = nil
    insert(result)
    refresh()
  }
}

@MainActor private final class KeyboardWaveform: UIView {
  private var history = MicrophoneHistory()

  func receive(rms: Float) {
    history.append(rms: rms)
    if isHidden { isHidden = false }
    setNeedsDisplay()
  }

  func clear() {
    history.reset()
    isHidden = true
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    WaveformRenderer.draw(history, in: context, size: bounds.size, color: UIColor.label.cgColor)
  }
}
