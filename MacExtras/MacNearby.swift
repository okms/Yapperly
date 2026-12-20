import AppKit
@preconcurrency import MultipeerConnectivity
import YapperCore

@MainActor
final class MacNearbyLink: NSObject {
  static let serviceType = "yapperly"
  private static let pairingContext = Data("explicit-pairing".utf8)

  private(set) var peers: [MCPeerID] = [] { didSet { onChange?() } }
  private(set) var connected: [MCPeerID] = [] { didSet { onChange?() } }
  private(set) var status = "Nearby devices are off." { didSet { onChange?() } }
  private(set) var invitationName: String? { didSet { onChange?() } }
  var onChange: (@MainActor () -> Void)?

  var displayName: String { localPeer.displayName }
  var isBrowsing: Bool { browser != nil }
  var pendingStyle: StudioStyle? { incoming.pendingStyle }
  var pendingPCM: Data? { incoming.pendingRecording }

  private let localPeer: MCPeerID
  private var session: MCSession?
  private var browser: MCNearbyServiceBrowser?
  private var advertiser: MCNearbyServiceAdvertiser?
  private var invitation: InvitationBox?
  private var pairedPeer: MCPeerID?
  private var invitationTimeout: Task<Void, Never>?
  private var connectionTimeout: Task<Void, Never>?
  private var incoming = NearbyTransfer.Receiver()

  override init() {
    let key = "nearbyPeerID"
    let suffix: String
    if let existing = UserDefaults.standard.string(forKey: key) {
      suffix = existing
    } else {
      suffix = String(UUID().uuidString.prefix(6)).lowercased()
      UserDefaults.standard.set(suffix, forKey: key)
    }
    localPeer = MCPeerID(displayName: "Yapperly-\(suffix)")
    super.init()
  }

  func start() {
    guard browser == nil else { return }
    let found = MCNearbyServiceBrowser(peer: localPeer, serviceType: Self.serviceType)
    let ad = MCNearbyServiceAdvertiser(
      peer: localPeer, discoveryInfo: ["v": "1"], serviceType: Self.serviceType)
    found.delegate = self
    ad.delegate = self
    browser = found
    advertiser = ad
    found.startBrowsingForPeers()
    ad.startAdvertisingPeer()
    status = "Looking for nearby Yapperly devices."
  }

  func stop() {
    browser?.stopBrowsingForPeers()
    advertiser?.stopAdvertisingPeer()
    browser = nil
    advertiser = nil
    declineInvitation()
    closeConnection()
    peers = []
    status = "Nearby devices are off."
  }

  func connect(_ peer: MCPeerID) {
    guard let browser, peers.contains(peer) else { return }
    guard session == nil, invitation == nil else {
      status = "Disconnect the current peer before connecting to another device."
      return
    }
    let session = openConnection(to: peer)
    browser.invitePeer(peer, to: session, withContext: Self.pairingContext, timeout: 25)
    status = "Waiting for \(peer.displayName) to accept."
  }

  func acceptInvitation() {
    guard let pending = invitation, advertiser != nil, session == nil else {
      declineInvitation()
      return
    }
    invitationTimeout?.cancel()
    invitationTimeout = nil
    invitation = nil
    invitationName = nil
    let session = openConnection(to: pending.peer)
    status = "Connecting to \(pending.peer.displayName)…"
    pending.handler(true, session)
  }

  func declineInvitation() {
    invitationTimeout?.cancel()
    invitationTimeout = nil
    invitation?.handler(false, nil)
    invitation = nil
    invitationName = nil
  }

  private func openConnection(to peer: MCPeerID) -> MCSession {
    let session = MCSession(peer: localPeer, securityIdentity: nil, encryptionPreference: .required)
    session.delegate = self
    self.session = session
    pairedPeer = peer
    connectionTimeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(26))
      guard !Task.isCancelled, let self, self.session === session, connected.isEmpty else { return }
      closeConnection()
      status = "The pairing request expired."
    }
    return session
  }

  private func closeConnection() {
    let closing = session
    session = nil
    pairedPeer = nil
    connectionTimeout?.cancel()
    connectionTimeout = nil
    closing?.disconnect()
    connected = []
    incoming = NearbyTransfer.Receiver()
  }

  private var activeConnection: (session: MCSession, peer: MCPeerID)? {
    guard let session, let pairedPeer, connected == [pairedPeer],
      session.connectedPeers == [pairedPeer]
    else { return nil }
    return (session, pairedPeer)
  }

  func sendStyle(_ style: StudioStyle) {
    guard let connection = activeConnection else {
      status = "Connect exactly one nearby device first."
      return
    }
    do {
      let packet = try NearbyTransfer.encodeStyle(style)
      try connection.session.send(packet, toPeers: [connection.peer], with: .reliable)
      status = "Writing settings sent for review."
    } catch {
      status = error.localizedDescription
    }
  }

  func acceptStyle(isBusy: Bool, save: (StudioStyle) -> String?) {
    guard activeConnection != nil, let style = pendingStyle else { return }
    guard !isBusy else {
      status = "Finish the current Yapperly recording before saving nearby writing settings."
      return
    }
    if let err = save(style) {
      status = err
    } else {
      incoming.discardStyle()
      status = "Writing settings received and saved."
    }
  }

  func discardStyle() {
    incoming.discardStyle()
    status = "The nearby writing settings were discarded."
  }

  func acceptRecording(isBusy: Bool, importPCM: (Data) -> Void) {
    guard activeConnection != nil, let pcm = pendingPCM else { return }
    guard !isBusy else {
      status = "Finish the current Yapperly recording before transcribing the nearby recording."
      return
    }
    importPCM(pcm)
    incoming.discardRecording()
    status = "Recording sent to Yapperly for transcription."
  }

  func discardRecording() {
    incoming.discardRecording()
    status = "The nearby recording was discarded."
  }

  private func receive(_ data: Data, on session: MCSession, from peer: MCPeerID) {
    guard let connection = activeConnection, connection.session === session,
      connection.peer == peer
    else { return }
    do {
      switch try incoming.receive(data) {
      case .style: status = "Writing settings are ready. Review and accept them to save."
      case .recording: status = "Recording received. Confirm before sending it for transcription."
      case .receivingRecording: status = "Receiving nearby recording…"
      case nil: break
      }
    } catch {
      status = error.localizedDescription
    }
  }

  private final class InvitationBox: @unchecked Sendable {
    let peer: MCPeerID
    let handler: (Bool, MCSession?) -> Void
    let id = UUID()
    init(peer: MCPeerID, _ handler: @escaping (Bool, MCSession?) -> Void) {
      self.peer = peer
      self.handler = handler
    }
  }
}

extension MacNearbyLink: MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate,
  MCSessionDelegate
{
  nonisolated func browser(
    _ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
    withDiscoveryInfo info: [String: String]?
  ) {
    guard info?["v"] == "1" else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.browser === browser, peerID != localPeer,
        !peers.contains(peerID)
      else { return }
      peers.append(peerID)
    }
  }

  nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.browser === browser else { return }
      peers.removeAll { $0 == peerID }
    }
  }

  nonisolated func advertiser(
    _ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
    withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void
  ) {
    let box = InvitationBox(peer: peerID, invitationHandler)
    DispatchQueue.main.async { [weak self] in
      guard let self, self.advertiser === advertiser, context == Self.pairingContext,
        self.session == nil, self.invitation == nil
      else {
        box.handler(false, nil)
        return
      }
      self.invitation = box
      self.invitationName = peerID.displayName
      self.status = "Review the nearby pairing request."
      self.invitationTimeout?.cancel()
      self.invitationTimeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(30))
        guard !Task.isCancelled, let self, self.invitation?.id == box.id else { return }
        self.declineInvitation()
        self.status = "The pairing request expired."
      }
    }
  }

  nonisolated func advertiser(
    _ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.advertiser === advertiser else { return }
      status = error.localizedDescription
    }
  }

  nonisolated func session(
    _ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.session === session else { return }
      guard peerID == pairedPeer, session.connectedPeers.count <= 1 else {
        closeConnection()
        status = "An unexpected device joined. The nearby connection was closed."
        return
      }
      switch state {
      case .connected:
        connectionTimeout?.cancel()
        connectionTimeout = nil
        connected = [peerID]
        status = "Connected securely to \(peerID.displayName)."
      case .connecting: status = "Connecting to \(peerID.displayName)…"
      case .notConnected:
        closeConnection()
        status = "Nearby device disconnected. Unsaved transfers were discarded."
      @unknown default: status = "Nearby connection changed."
      }
    }
  }

  nonisolated func session(
    _ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID
  ) {
    DispatchQueue.main.async { [weak self] in self?.receive(data, on: session, from: peerID) }
  }

  nonisolated func session(
    _ session: MCSession, didReceive stream: InputStream, withName streamName: String,
    fromPeer peerID: MCPeerID
  ) { stream.close() }

  nonisolated func session(
    _ session: MCSession, didStartReceivingResourceWithName resourceName: String,
    fromPeer peerID: MCPeerID, with progress: Progress
  ) { progress.cancel() }

  nonisolated func session(
    _ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
    fromPeer peerID: MCPeerID, at localURL: URL?, withError error: (any Error)?
  ) {}
}

@MainActor
final class NearbySheetController: NSWindowController {
  private let link = MacNearbyLink()
  private let currentStyleJSON: @Sendable () -> Data?
  private let isBusy: @Sendable () -> Bool
  private let receivedAudioDisclosure: @Sendable () -> String
  private let onAcceptStyleJSON: @Sendable (Data) -> String?
  private let onAcceptPCM: @Sendable (Data) -> Void

  private weak var hostWindow: NSWindow?
  private var onDismiss: (() -> Void)?
  private var shownInvitation: String?

  private let stack = NSStackView()

  init(
    currentStyleJSON: @escaping @Sendable () -> Data?,
    isBusy: @escaping @Sendable () -> Bool,
    receivedAudioDisclosure: @escaping @Sendable () -> String,
    onAcceptStyleJSON: @escaping @Sendable (Data) -> String?,
    onAcceptPCM: @escaping @Sendable (Data) -> Void
  ) {
    self.currentStyleJSON = currentStyleJSON
    self.isBusy = isBusy
    self.receivedAudioDisclosure = receivedAudioDisclosure
    self.onAcceptStyleJSON = onAcceptStyleJSON
    self.onAcceptPCM = onAcceptPCM
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 510, height: 500),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: false)
    sheet.colorSpace = .sRGB
    sheet.title = "Nearby devices"
    sheet.isReleasedWhenClosed = false
    super.init(window: sheet)
    buildUI()
    link.onChange = { [weak self] in self?.refresh() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
    guard let sheet = window else { return }
    hostWindow = parent
    self.onDismiss = onDismiss
    refresh()
    parent.beginSheet(sheet) { [weak self] _ in
      guard let self else { return }
      self.link.stop()
      self.onDismiss?()
      self.onDismiss = nil
    }
  }

  private func buildUI() {
    guard let content = window?.contentView else { return }
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.translatesAutoresizingMaskIntoConstraints = false

    let docView = NSView()
    docView.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    docView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -20),
      docView.widthAnchor.constraint(equalToConstant: 490),
    ])
    scroll.documentView = docView

    let doneButton = NSButton(title: "Done", target: self, action: #selector(doneTapped))
    doneButton.bezelStyle = .rounded
    doneButton.keyEquivalent = "\r"
    doneButton.translatesAutoresizingMaskIntoConstraints = false

    content.addSubview(scroll)
    content.addSubview(doneButton)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: content.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: doneButton.topAnchor, constant: -12),
      doneButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
      doneButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
    ])
  }

  private func refresh() {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }

    let headerRow = NSStackView()
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    let title = NSTextField(labelWithString: "Nearby device")
    title.font = .systemFont(ofSize: 16, weight: .semibold)
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    headerRow.addArrangedSubview(title)
    headerRow.addArrangedSubview(spacer)
    if link.isBrowsing {
      let stopBtn = NSButton(title: "Stop", target: self, action: #selector(stopBrowsing))
      stopBtn.controlSize = .small
      headerRow.addArrangedSubview(stopBtn)
    }
    stack.addArrangedSubview(headerRow)
    headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    let idLabel = NSTextField(
      wrappingLabelWithString: "This device is \(link.displayName). Select a discovered peer to pair.")
    idLabel.font = .systemFont(ofSize: 12)
    idLabel.textColor = .secondaryLabelColor
    stack.addArrangedSubview(idLabel)

    let statusLabel = NSTextField(wrappingLabelWithString: link.status)
    statusLabel.font = .systemFont(ofSize: 12)
    statusLabel.textColor = .secondaryLabelColor
    stack.addArrangedSubview(statusLabel)

    if !link.isBrowsing {
      let findBtn = NSButton(
        title: "Find nearby Yapperly devices", target: self, action: #selector(startBrowsing))
      stack.addArrangedSubview(findBtn)
    }

    for (idx, peer) in link.peers.enumerated() {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      let name = NSTextField(labelWithString: peer.displayName)
      let sp = NSView()
      sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let connectBtn = NSButton(title: "Connect", target: self, action: #selector(connectPeer(_:)))
      connectBtn.tag = idx
      connectBtn.bezelStyle = .rounded
      row.addArrangedSubview(name)
      row.addArrangedSubview(sp)
      row.addArrangedSubview(connectBtn)
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    if !link.connected.isEmpty {
      for peer in link.connected {
        let lbl = NSTextField(labelWithString: "🔒 Connected securely to \(peer.displayName)")
        lbl.font = .systemFont(ofSize: 13, weight: .medium)
        stack.addArrangedSubview(lbl)
      }
      let sendBtn = NSButton(
        title: "Send writing settings", target: self, action: #selector(sendStyleTapped))
      stack.addArrangedSubview(sendBtn)

      if let style = link.pendingStyle {
        let box = NSBox()
        box.title = "Incoming writing settings"
        box.translatesAutoresizingMaskIntoConstraints = false
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        inner.translatesAutoresizingMaskIntoConstraints = false
        let desc = NSTextField(
          wrappingLabelWithString:
            "Saving replaces the presets, dictionary, replacement rules and model instructions on this device. Whether the dictionary is sent to providers stays as it is set here.")
        desc.font = .systemFont(ofSize: 12)
        inner.addArrangedSubview(desc)

        for preset in style.presets {
          let label = preset.id == style.active ? "\(preset.name) (active)" : preset.name
          let presetLabel = NSTextField(
            wrappingLabelWithString:
              "• \(label): \(preset.instruction.isEmpty ? "No cleanup instruction." : preset.instruction)"
          )
          presetLabel.font = .systemFont(ofSize: 11)
          inner.addArrangedSubview(presetLabel)
        }
        if !style.vocabulary.isEmpty {
          let vocab = NSTextField(wrappingLabelWithString: "Vocabulary: \(style.vocabulary)")
          vocab.font = .systemFont(ofSize: 11)
          inner.addArrangedSubview(vocab)
        }
        if !style.rules.isEmpty {
          let rules = NSTextField(wrappingLabelWithString: "Replacement rules: \(style.rules)")
          rules.font = .systemFont(ofSize: 11)
          inner.addArrangedSubview(rules)
        }
        if !style.modelInstructions.isEmpty {
          let summary = style.modelInstructions
            .map { "\($0.role.label) · \($0.model): \($0.instruction)" }
            .joined(separator: "\n")
          let models = NSTextField(wrappingLabelWithString: "Model instructions:\n\(summary)")
          models.font = .systemFont(ofSize: 11)
          inner.addArrangedSubview(models)
        }
        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        let accept = NSButton(
          title: "Accept and save settings", target: self, action: #selector(acceptStyleTapped))
        let discard = NSButton(
          title: "Discard writing settings", target: self, action: #selector(discardStyleTapped))
        btnRow.addArrangedSubview(accept)
        btnRow.addArrangedSubview(discard)
        inner.addArrangedSubview(btnRow)

        box.contentView = inner
        NSLayoutConstraint.activate([
          inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
          inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
          inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
          inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
        ])
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }

      if let pcm = link.pendingPCM {
        let info = NSTextField(
          wrappingLabelWithString:
            "Received \(pcm.count / 32_000) seconds of audio. It stays on this device until you accept."
        )
        info.font = .systemFont(ofSize: 12)
        stack.addArrangedSubview(info)

        let disclosure = NSTextField(wrappingLabelWithString: receivedAudioDisclosure())
        disclosure.font = .systemFont(ofSize: 12)
        disclosure.textColor = .secondaryLabelColor
        stack.addArrangedSubview(disclosure)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.addArrangedSubview(
          NSButton(
            title: "Send to transcription", target: self, action: #selector(acceptRecordingTapped)))
        row.addArrangedSubview(
          NSButton(title: "Discard", target: self, action: #selector(discardRecordingTapped)))
        stack.addArrangedSubview(row)
      }
    } else {
      let note = NSTextField(
        wrappingLabelWithString:
          "Both devices must agree to pair. Pairing uses a direct encrypted connection between your devices."
      )
      note.font = .systemFont(ofSize: 11)
      note.textColor = .secondaryLabelColor
      stack.addArrangedSubview(note)
    }

    if let invitee = link.invitationName, shownInvitation != invitee, let sheet = window {
      shownInvitation = invitee
      let alert = NSAlert()
      alert.messageText = "Allow \(invitee) to connect?"
      alert.informativeText =
        "This encrypted connection can send audio and writing settings between these devices."
      alert.addButton(withTitle: "Accept pairing")
      alert.addButton(withTitle: "Decline")
      alert.beginSheetModal(for: sheet) { [weak self] response in
        guard let self else { return }
        self.shownInvitation = nil
        if response == .alertFirstButtonReturn {
          self.link.acceptInvitation()
        } else {
          self.link.declineInvitation()
        }
      }
    }
  }

  @objc private func startBrowsing() { link.start() }
  @objc private func stopBrowsing() { link.stop() }
  @objc private func connectPeer(_ sender: NSButton) {
    guard sender.tag >= 0, sender.tag < link.peers.count else { return }
    link.connect(link.peers[sender.tag])
  }
  @objc private func sendStyleTapped() {
    guard let data = currentStyleJSON(),
      let style = try? JSONDecoder().decode(StudioStyle.self, from: data)
    else { return }
    link.sendStyle(style)
  }
  @objc private func acceptStyleTapped() {
    link.acceptStyle(isBusy: isBusy()) { style in
      guard let data = try? JSONEncoder().encode(style) else { return "Could not encode settings." }
      return onAcceptStyleJSON(data)
    }
  }
  @objc private func discardStyleTapped() { link.discardStyle() }
  @objc private func acceptRecordingTapped() {
    link.acceptRecording(isBusy: isBusy()) { pcm in onAcceptPCM(pcm) }
  }
  @objc private func discardRecordingTapped() { link.discardRecording() }
  @objc private func doneTapped() {
    guard let sheet = window else { return }
    hostWindow?.endSheet(sheet)
  }
}
