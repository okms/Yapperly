@preconcurrency import MultipeerConnectivity
import SwiftUI
import YapperCore

@MainActor
final class NearbyLink: NSObject, ObservableObject {
  static let serviceType = "yapperly"
  private static let pairingContext = Data("explicit-pairing".utf8)
  @Published private(set) var peers: [MCPeerID] = []
  @Published private(set) var connected: [MCPeerID] = []
  @Published private(set) var status = "Nearby devices are off."
  @Published private(set) var invitationName: String?
  @Published private(set) var recording = false
  @Published private(set) var requestingMicrophone = false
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
  #if os(iOS)
  private let microphone = Microphone()
  private var capture: Task<Void, Never>?
  private var captured = Data()
  #endif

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
    #if os(iOS)
    if capture != nil { cancelRecording() }
    #endif
    closing?.disconnect()
    connected = []
    incoming = NearbyTransfer.Receiver()
  }

  private var activeConnection: (session: MCSession, peer: MCPeerID)? {
    guard let session, let pairedPeer, connected == [pairedPeer],
      session.connectedPeers == [pairedPeer] else { return nil }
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

  func acceptStyle(using recorder: Recorder) {
    guard activeConnection != nil, let style = pendingStyle else { return }
    guard !recorder.busy else {
      status = "Finish the current Yapperly recording before saving nearby writing settings."
      return
    }
    do {
      try recorder.saveStyle(style.keepingSharingChoice(of: recorder.style))
      incoming.discardStyle()
      status = "Writing settings received and saved."
    } catch {
      status = error.localizedDescription
    }
  }

  func discardStyle() {
    incoming.discardStyle()
    status = "The nearby writing settings were discarded."
  }

  func acceptRecording(using recorder: Recorder) {
    guard activeConnection != nil, let pcm = pendingPCM else { return }
    guard !recorder.busy else {
      status = "Finish the current Yapperly recording before transcribing the nearby recording."
      return
    }
    recorder.importPCM(pcm)
    incoming.discardRecording()
    status = "Recording sent to Yapperly for transcription."
  }

  func discardRecording() {
    incoming.discardRecording()
    status = "The nearby recording was discarded."
  }

  #if os(iOS)
  func beginRemoteRecording(voiceIsolation: Bool) {
    guard let connection = activeConnection else {
      status = "Connect to your Mac before starting the remote microphone."
      return
    }
    guard !recording, !requestingMicrophone else { return }
    requestingMicrophone = true
    captured.removeAll(keepingCapacity: true)
    status = "Requesting microphone access."
    capture = Task { [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled { clearRecording() }
      }
      let access = await AccessGuide.requestMicrophone()
      guard !Task.isCancelled, requestingMicrophone else { return }
      requestingMicrophone = false
      guard activeConnection?.session === connection.session else {
        status = "The receiving device disconnected."
        return
      }
      guard access == .allowed else {
        status = "Microphone access is required. Check Settings."
        return
      }
      do {
        let frames = try microphone.start(voiceIsolation: voiceIsolation)
        recording = true
        status = "Remote microphone is listening."
        for try await frame in frames {
          try Task.checkCancellation()
          if captured.count > NearbyTransfer.maximumRecordingBytes - frame.pcm.count {
            status = "Ten-minute limit reached. Sending this recording."
            microphone.stop()
            break
          }
          captured.append(frame.pcm)
        }
        try Task.checkCancellation()
        guard !captured.isEmpty else {
          status = "No remote audio was recorded."
          return
        }
        try NearbyTransfer.sendRecording(captured) { packet in
          guard activeConnection?.session === connection.session else {
            throw Problem("The receiving device disconnected.")
          }
          try connection.session.send(packet, toPeers: [connection.peer], with: .reliable)
        }
        status = "Recording sent to the connected device."
      } catch {
        if !Task.isCancelled { status = error.localizedDescription }
      }
    }
  }

  func finishRemoteRecording() {
    if requestingMicrophone {
      cancelRecording()
      status = "Remote recording cancelled before the microphone started."
      return
    }
    guard recording else { return }
    microphone.stop()
  }

  func cancelRecording() {
    capture?.cancel()
    clearRecording()
    status = "Remote recording cancelled."
  }

  private func clearRecording() {
    capture = nil
    requestingMicrophone = false
    microphone.stop()
    captured.removeAll(keepingCapacity: false)
    recording = false
  }
  #endif

  private func receive(_ data: Data, on session: MCSession, from peer: MCPeerID) {
    guard let connection = activeConnection, connection.session === session,
      connection.peer == peer else { return }
    do {
      switch try incoming.receive(data) {
      case .style: status = "Writing settings are ready. Review and accept them to save."
      case .recording: status = "Recording received. Confirm before sending it for transcription."
      case .receivingRecording:
        let next = "Receiving nearby recording…"
        if status != next { status = next }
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

extension NearbyLink: MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate,
  MCSessionDelegate {
  nonisolated func browser(
    _ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
    withDiscoveryInfo info: [String: String]?
  ) {
    guard info?["v"] == "1" else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.browser === browser, peerID != localPeer,
        !peers.contains(peerID) else { return }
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
      else { box.handler(false, nil); return }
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

struct NearbyView: View {
  let recorder: Recorder
  @StateObject private var link = NearbyLink()
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Nearby device", systemImage: "dot.radiowaves.left.and.right")
          .font(.headline)
        Spacer()
        if link.isBrowsing {
          Button("Stop") { link.stop() }.controlSize(.small)
        }
      }
      Text("This device is \(link.displayName). Select a discovered peer to pair.")
        .font(.caption).foregroundStyle(.secondary)
      Text(link.status).font(.footnote).foregroundStyle(.secondary)
      if !link.isBrowsing {
        Button("Find nearby Yapperly devices", systemImage: "antenna.radiowaves.left.and.right") {
          link.start()
        }.buttonStyle(.bordered)
      }
      ForEach(link.peers, id: \.self) { peer in
        HStack {
          Text(peer.displayName).lineLimit(1)
          Spacer()
          Button("Connect") { link.connect(peer) }.buttonStyle(.borderedProminent)
        }
      }
      if !link.connected.isEmpty {
        ForEach(link.connected, id: \.self) { peer in
          Label("Connected securely to \(peer.displayName)", systemImage: "lock.shield")
            .font(.subheadline)
        }
        Button("Send writing settings") { link.sendStyle(recorder.style) }
          .buttonStyle(.bordered)
        if let style = link.pendingStyle {
          DisclosureGroup("Review incoming writing settings") {
            VStack(alignment: .leading, spacing: 8) {
              Text("Saving replaces the presets, dictionary, replacement rules and model instructions on this device. Whether the dictionary is sent to providers stays as it is set here.")
              ForEach(style.presets) { preset in
                DisclosureGroup {
                  if !preset.bundleIDs.isEmpty {
                    Text("App identifiers: \(preset.bundleIDs.joined(separator: ", "))")
                  }
                  if !preset.urlDomains.isEmpty {
                    Text("Browser domains: \(preset.urlDomains.joined(separator: ", "))")
                  }
                  if !preset.languagesOverride.isEmpty {
                    Text("Languages override: \(preset.languagesOverride.joined(separator: ", "))")
                  }
                  if let cleanupOverride = preset.enableCleanupOverride {
                    Text(cleanupOverride ? "Cleanup: Use if enabled in Settings" : "Cleanup: Skip cleanup")
                  }
                  Text(verbatim: preset.instruction.isEmpty ? "No cleanup instruction." : preset.instruction)
                } label: {
                  Text(verbatim: preset.id == style.active ? "\(preset.name) (active)" : preset.name)
                }
              }
              if !style.vocabulary.isEmpty {
                DisclosureGroup("Vocabulary") { Text(verbatim: style.vocabulary) }
              }
              if !style.rules.isEmpty {
                DisclosureGroup("Replacement rules") { Text(verbatim: style.rules) }
              }
              if !style.modelInstructions.isEmpty {
                DisclosureGroup("Model instructions") {
                  VStack(alignment: .leading, spacing: 6) {
                    ForEach(style.modelInstructions) { entry in
                      Text(verbatim: "\(entry.role.label) · \(entry.model): \(entry.instruction)")
                    }
                  }
                }
              }
              Button("Accept and save settings") { link.acceptStyle(using: recorder) }
                .buttonStyle(.borderedProminent)
            }.font(.footnote)
          }
          Button("Discard writing settings", role: .destructive) { link.discardStyle() }
            .buttonStyle(.bordered)
        }
        if let pcm = link.pendingPCM {
          Text("Received \(pcm.count / 32_000) seconds of audio. It stays on this device until you accept.")
            .font(.footnote)
          Text(receivedAudioDisclosure)
            .font(.footnote).foregroundStyle(.secondary)
          HStack {
            Button("Send to transcription", systemImage: "checkmark") {
              link.acceptRecording(using: recorder)
            }.buttonStyle(.borderedProminent)
            Button("Discard", role: .destructive) { link.discardRecording() }
              .buttonStyle(.bordered)
          }
        }
        #if os(iOS)
        if link.requestingMicrophone {
          HStack {
            Text("Waiting for microphone permission…").font(.footnote)
            Button("Cancel", role: .destructive) { link.cancelRecording() }
              .buttonStyle(.bordered)
          }
        } else if link.recording || !recorder.busy {
          Text("The audio goes to the paired device when you finish or reach the ten-minute limit.")
            .font(.footnote).foregroundStyle(.secondary)
          HStack {
            Button(link.recording ? "Finish remote recording" : "Start remote microphone") {
              link.recording
                ? link.finishRemoteRecording()
                : link.beginRemoteRecording(voiceIsolation: recorder.options.voiceIsolation)
            }.buttonStyle(.borderedProminent).disabled(link.connected.isEmpty)
            if link.recording {
              Button("Cancel", role: .destructive) { link.cancelRecording() }.buttonStyle(.bordered)
            }
          }
        } else {
          Text("Finish the current Yapperly recording before using the remote microphone.")
            .font(.footnote).foregroundStyle(.secondary)
        }
        #endif
      } else {
        Text("Both devices must agree to pair. Pairing uses a direct encrypted connection between your devices.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .onDisappear { link.stop() }
    .confirmationDialog(
      "Allow \(link.invitationName ?? "nearby device") to connect?",
      isPresented: Binding(get: { link.invitationName != nil }, set: { if !$0 { link.declineInvitation() } })
    ) {
      Button("Accept pairing") { link.acceptInvitation() }
      Button("Decline", role: .cancel) { link.declineInvitation() }
    } message: {
      Text("This encrypted connection can send audio and writing settings between these devices.")
    }
  }

  private var receivedAudioDisclosure: String {
    let options = recorder.style.configured(recorder.options)
    let compatibleHost = URL(string: options.base)?.host
    let provider = options.route == .compatible
      ? (compatibleHost ?? "your configured compatible provider") : options.route.provider
    let speech = options.route.isLocal
      ? "After you accept, \(options.localRecognizerName) transcribes the audio on this device."
      : "After you accept, the audio goes to \(provider) for transcription."
    let editor = options.editor == .google ? "Google" : (compatibleHost ?? "your configured compatible provider")
    let cleanup = options.polish
      ? " Cleanup sends the transcript and instructions to \(editor)."
      : " Cleanup is off."
    return speech + cleanup
  }
}
