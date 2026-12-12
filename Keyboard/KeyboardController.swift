import UIKit
import YapperCore

@MainActor final class KeyboardController: UIInputViewController {
  private static let previewHeight: CGFloat = 64
  private let action = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private let status = UILabel()
  private lazy var listeningStatusHeight = status.heightAnchor.constraint(equalToConstant: Self.previewHeight)
  private let preview = UITextView()
  private let meter = KeyboardWaveform()
  private let body = UIStackView()
  private let model = UIButton(type: .system)
  private let choicesView = UIScrollView()
  private let rows = UIStackView()
  private var pickerRevision: UUID?
  private var displayedRevision: UUID?
  private var poll: Task<Void, Never>?
  private var work: Task<Void, Never>?
  private var stopCapture: (() -> Void)?
  private var take = KeyboardTake()
  private var current: Handoff?
  private var message: String?
  private var provider: KeyboardProvider?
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
    preview.isEditable = false
    preview.isSelectable = false
    preview.isUserInteractionEnabled = false
    preview.backgroundColor = .clear
    preview.textColor = .label
    preview.font = .preferredFont(forTextStyle: .body)
    preview.adjustsFontForContentSizeCategory = true
    preview.textContainerInset = .zero
    preview.accessibilityIdentifier = "livePreview"
    preview.accessibilityLabel = "Live transcription"
    preview.isHidden = true
    body.axis = .vertical
    body.spacing = 6
    body.addArrangedSubview(status)
    body.addArrangedSubview(preview)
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
    choicesView.translatesAutoresizingMaskIntoConstraints = false
    choicesView.isHidden = true
    rows.axis = .vertical
    rows.spacing = 5
    rows.translatesAutoresizingMaskIntoConstraints = false
    choicesView.addSubview(rows)
    view.addSubview(choicesView)
    let content = choicesView.contentLayoutGuide
    let meterHeight = meter.heightAnchor.constraint(equalToConstant: 28)
    meterHeight.priority = UILayoutPriority(999)
    meterHeight.isActive = true
    let height = view.heightAnchor.constraint(equalToConstant: 240)
    height.priority = .defaultHigh
    NSLayoutConstraint.activate([
      choicesView.topAnchor.constraint(equalTo: body.topAnchor),
      choicesView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
      choicesView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
      choicesView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
      rows.topAnchor.constraint(equalTo: content.topAnchor),
      rows.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      rows.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      rows.widthAnchor.constraint(equalTo: choicesView.frameLayoutGuide.widthAnchor),
      height, stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
      header.heightAnchor.constraint(equalToConstant: 46),
      action.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
    ])
    let previewHeight = preview.heightAnchor.constraint(equalToConstant: Self.previewHeight)
    previewHeight.priority = .defaultHigh
    previewHeight.isActive = true
    listeningStatusHeight.priority = previewHeight.priority
    refresh()
  }

  private func displayPreview(_ text: String) {
    preview.isHidden = text.isEmpty
    status.isHidden = !text.isEmpty
    guard preview.text != text else { return }
    preview.text = text
    preview.accessibilityValue = text
    guard !text.isEmpty else { return }
    view.layoutIfNeeded()
    preview.layoutIfNeeded()
    let offset = max(0, preview.contentSize.height - preview.bounds.height)
    preview.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
  }

  private func setPickerVisible(_ visible: Bool) {
    choicesView.isHidden = !visible
    body.alpha = visible ? 0 : 1
    body.accessibilityElementsHidden = visible
    body.isUserInteractionEnabled = !visible
    if !visible { pickerRevision = nil }
  }

  private func updateModel(_ choice: KeyboardChoice?, canSwitch: Bool) {
    if pickerRevision != nil && (!canSwitch || pickerRevision != displayedRevision) { setPickerVisible(false) }
    let title = choice.map { Self.mode($0.route) } ?? "Yapperly"
    let symbol = canSwitch ? (choicesView.isHidden ? "chevron.down" : "chevron.up") : nil
    let subtitle = choice?.model
    if model.configuration?.title == title, model.configuration?.subtitle == subtitle,
      model.isUserInteractionEnabled == canSwitch, model.isSelected == !choicesView.isHidden { return }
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
    model.isSelected = !choicesView.isHidden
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
    guard choicesView.isHidden else {
      setPickerVisible(false)
      refresh()
      return
    }
    guard hasFullAccess, take.id == nil, Bridge.read() == nil,
      let menu = Bridge.keyboardMenu, displayedRevision == menu.revision else { refresh(); return }
    let revision = menu.revision
    let choices = menu.choices
    guard choices.count > 1 else { refresh(); return }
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
    setPickerVisible(false)
    status.text = nil
    displayPreview("")
    super.viewWillDisappear(animated)
  }

  private func show(_ title: String, _ symbol: String, _ detail: String,
                    enabled: Bool = true, cancellable: Bool = false) {
    status.text = detail
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.alpha = cancellable ? 1 : 0
    cancel.isEnabled = cancellable
    action.isEnabled = enabled
    let timer = take.phase == .listening ? String(format: "%d:%02d", take.seconds / 60, take.seconds % 60) : nil
    if action.configuration?.title == title && action.configuration?.subtitle == timer { return }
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
    let choices = menu?.choices ?? []
    let selected = provider?.choice ?? choices.first { $0.route == menu?.route }
    let route = selected?.route
    updateModel(selected, canSwitch: take.id == nil && choices.count > 1)
    listeningStatusHeight.isActive = take.phase == .listening && route?.isLive == true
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
        message ?? detail ?? "Open Yapperly to set up your provider.")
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
    guard hasFullAccess, choicesView.isHidden else { refresh(); return }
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
    meter.clear()
    displayPreview("")
    deadline?.cancel()
    work?.cancel()
    work = nil
    liveInput?.finish(throwing: CancellationError())
    liveInput = nil
    provider = nil
    stopCapture?()
    stopCapture = nil
    if hasFullAccess { Bridge.keyboardNotice = reason }
    message = reason?.errorDescription
  }

  @available(iOS 26.0, *)
  private func start() {
    message = nil
    do {
      let revision = displayedRevision
      let selected = try Bridge.keyboardProvider()
      guard let revision, revision == Bridge.keyboardRevision else { throw KeyboardNotice.setup }
      self.revision = revision
      let id = try take.start(document: textDocumentProxy.documentIdentifier,
        fullAccess: hasFullAccess, hostBusy: Bridge.read() != nil, streaming: selected.options.route.isLive)
      provider = selected
      work = Task { [weak self] in
        do {
          if selected.requiresSpeechAssets {
            Bridge.keyboardNotice = .checkingLanguage
            try await KeyboardSpeech.check(locale: Self.locale(selected))
          }
          guard let self, take.id == id, hasFullAccess else { return }
          Bridge.keyboardNotice = .openingMicrophone
          let capture = VoiceCapture()
          stopCapture = { capture.stop() }
          capture.start(in: view, onFrame: { [weak self] frame in
            self?.receive(frame, id: id)
          }, onFailure: { [weak self] reason in
            if self?.take.id == id { self?.reset(reason) }
          })
        } catch {
          if self?.take.id == id { self?.reset(error as? KeyboardNotice ?? .recognition) }
        }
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
      try take.append(frame, id: id)
      meter.receive(frame)
      if first {
        refresh()
        guard take.id == id else { return }
        Bridge.keyboardNotice = .listening
        if provider.options.route.isLive {
          let (frames, sink) = AsyncThrowingStream<Data, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(256))
          liveInput = sink
          work = Task { [weak self] in
            do {
              try Task.checkCancellation()
              let socket = try Client.live(provider.options.route, key: provider.key)
              let (updates, sink) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
              let listener = Task { [weak self] in
                for await transcript in updates {
                  guard let self, !Task.isCancelled, self.take.id == id else { return }
                  self.take.preview(transcript, id: id)
                  self.displayPreview(self.take.previewText)
                }
              }
              defer {
                sink.finish()
                listener.cancel()
              }
              let result = try await provider.stream(frames, using: socket) { update in
                sink.yield(update)
              }
              self?.deliver(result, id: id)
            } catch {
              if self?.take.id == id { self?.reset(.providerFailed) }
            }
          }
        }
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(600)) } catch { return }
          self?.finish(id)
        }
      }
      if let liveInput, case .dropped = liveInput.yield(frame) {
        reset(.providerFailed)
        return
      }
      if take.atLimit { finish(id) }
    } catch { reset(.audio) }
  }

  @available(iOS 26.0, *)
  private func finish(_ id: UUID) {
    guard take.id == id, take.phase == .listening, let provider else { return }
    deadline?.cancel()
    meter.clear()
    stopCapture?()
    stopCapture = nil
    do {
      let pcm = try take.finish(id: id)
      refresh()
      guard take.id == id else { return }
      Bridge.keyboardNotice = .transcribing
      if let liveInput {
        liveInput.finish()
        self.liveInput = nil
        return
      }
      work = Task { [weak self] in
        do {
          let text: String
          if provider.requiresSpeechAssets {
            text = try await KeyboardSpeech.transcribe(pcm, locale: Self.locale(provider))
          } else {
            text = try await provider.batch(pcm)
          }
          self?.deliver(text, id: id)
        } catch {
          let fallback: KeyboardNotice = provider.requiresSpeechAssets ? .recognition : .providerFailed
          if self?.take.id == id { self?.reset(error as? KeyboardNotice ?? fallback) }
        }
      }
    } catch { reset(.audio) }
  }

  private func deliver(_ text: String, id: UUID) {
    guard take.id == id else { return }
    refresh()
    guard take.id == id else { return }
    guard let result = take.complete(text, id: id, document: textDocumentProxy.documentIdentifier)
    else { reset(.noSpeech); return }
    provider = nil
    work = nil
    Bridge.keyboardNotice = nil
    insert(result)
    refresh()
  }
}

@MainActor private final class KeyboardWaveform: UIView {
  private var history = MicrophoneHistory()

  func receive(_ frame: Data) {
    history.append(pcm: frame)
    isHidden = false
    setNeedsDisplay()
  }

  func clear() {
    history.reset()
    isHidden = true
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    context.setFillColor(UIColor.label.cgColor)
    WaveformRenderer.draw(history, in: context, size: bounds.size)
  }
}
