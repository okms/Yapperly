import AVFoundation
@preconcurrency import MultipeerConnectivity
import SwiftUI
import YapperCore

@MainActor
final class NearbyLink: NSObject, ObservableObject {
  static let serviceType = "yapperly"
  @Published private(set) var peers: [MCPeerID] = []
  @Published private(set) var connected: [MCPeerID] = []
  @Published private(set) var status = "Nearby devices are off."
  @Published private(set) var invitationName: String?
  @Published private(set) var pendingStyle: StudioStyle?
  @Published private(set) var pendingPCM: Data?
  @Published private(set) var recording = false
  @Published private(set) var requestingMicrophone = false
  var displayName: String { localPeer.displayName }

  private let localPeer: MCPeerID
  private let session: MCSession
  private var browser: MCNearbyServiceBrowser?
  private var advertiser: MCNearbyServiceAdvertiser?
  private var invitation: InvitationBox?
  private var connectingPeer: MCPeerID?
  private var invitationTimeout: Task<Void, Never>?
  private let microphone = Microphone()
  private var capture: Task<Void, Never>?
  private var captured = Data()
  private var incomingID: UUID?
  private var incomingCount = 0
  private var incomingNext = 0
  private var incomingPCM = Data()
  var onPCM: ((Data) -> Void)?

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
    session = MCSession(peer: localPeer, securityIdentity: nil, encryptionPreference: .required)
    super.init()
    session.delegate = self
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
    invitationTimeout?.cancel()
    invitationTimeout = nil
    if let invitation { invitation.handler(false, nil) }
    invitation = nil
    invitationName = nil
    #if os(iOS)
    if recording { cancelRecording() }
    #endif
    session.disconnect()
    peers = []
    connected = []
    connectingPeer = nil
    pendingPCM = nil
    pendingStyle = nil
    resetIncoming()
    status = "Nearby devices are off."
  }

  func connect(_ peer: MCPeerID) {
    guard session.connectedPeers.isEmpty, connectingPeer == nil, invitation == nil else {
      status = "Disconnect the current peer before connecting to another device."
      return
    }
    connectingPeer = peer
    browser?.invitePeer(peer, to: session, withContext: Data("explicit-pairing".utf8), timeout: 25)
    status = "Waiting for \(peer.displayName) to accept."
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(26))
      guard let self, self.connectingPeer == peer, self.session.connectedPeers.isEmpty else { return }
      self.connectingPeer = nil
      self.status = "The pairing request expired."
    }
  }

  func acceptInvitation() {
    guard let pending = invitation, session.connectedPeers.isEmpty, connectingPeer == nil else {
      declineInvitation()
      return
    }
    invitationTimeout?.cancel()
    invitationTimeout = nil
    connectingPeer = pending.peer
    pending.handler(true, session)
    invitation = nil
    invitationName = nil
  }

  func declineInvitation() {
    invitationTimeout?.cancel()
    invitationTimeout = nil
    invitation?.handler(false, nil)
    invitation = nil
    invitationName = nil
  }

  func sendStyle(_ style: StudioStyle) throws {
    guard session.connectedPeers.count == 1 else {
      throw Problem("Connect exactly one nearby device first.")
    }
    let data = try JSONEncoder().encode(style.validated())
    let packet = try JSONEncoder().encode(Packet(kind: .style, id: UUID(), index: 0, count: 1, data: data))
    try session.send(packet, toPeers: session.connectedPeers, with: .reliable)
  }

  func acceptStyle(using recorder: Recorder) {
    guard let style = pendingStyle else { return }
    do {
      try recorder.saveStyle(style)
      pendingStyle = nil
      status = "Writing settings received and saved."
    } catch {
      status = error.localizedDescription
    }
  }

  func acceptRecording() {
    guard let pcm = pendingPCM else { return }
    pendingPCM = nil
    onPCM?(pcm)
    status = "Recording sent to Yapperly for transcription."
  }

  func discardRecording() {
    pendingPCM = nil
    status = "The nearby recording was discarded."
  }

  #if os(iOS)
  func beginRemoteRecording() {
    guard !session.connectedPeers.isEmpty else {
      status = "Connect to your Mac before starting the remote microphone."
      return
    }
    guard !recording, !requestingMicrophone else { return }
    requestingMicrophone = true
    captured.removeAll(keepingCapacity: true)
    status = "Requesting microphone access."
    capture = Task { [weak self] in
      guard let self else { return }
      let access = await AccessGuide.requestMicrophone()
      guard !Task.isCancelled, requestingMicrophone else { return }
      requestingMicrophone = false
      guard access == .allowed else {
        status = "Microphone access is required. Check Settings."
        return
      }
      do {
        let frames = try microphone.start()
        recording = true
        status = "Remote microphone is listening."
        for try await frame in frames {
          try Task.checkCancellation()
          if captured.count > 19_200_000 - frame.pcm.count {
            status = "Ten-minute limit reached. Sending this recording."
            microphone.stop()
            break
          }
          captured.append(frame.pcm)
        }
        guard !Task.isCancelled, !captured.isEmpty else { return }
        try sendPCM(captured)
        captured.removeAll(keepingCapacity: false)
        recording = false
        status = "Recording sent to the connected device."
      } catch {
        microphone.stop()
        captured.removeAll(keepingCapacity: false)
        recording = false
        requestingMicrophone = false
        status = error.localizedDescription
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
    capture = nil
    requestingMicrophone = false
    microphone.stop()
    captured.removeAll(keepingCapacity: false)
    recording = false
    status = "Remote recording cancelled."
  }
  #endif

  func sendPCM(_ pcm: Data) throws {
    guard session.connectedPeers.count == 1 else {
      throw Problem("Connect exactly one receiving device first.")
    }
    guard !pcm.isEmpty, pcm.count <= 19_200_000 else {
      throw Problem("Remote recordings are limited to ten minutes.")
    }
    let chunkSize = 256 * 1024
    let count = (pcm.count + chunkSize - 1) / chunkSize
    let id = UUID()
    for index in 0..<count {
      let lower = index * chunkSize
      let upper = min(lower + chunkSize, pcm.count)
      let chunk = Packet(kind: .pcm, id: id, index: index, count: count, data: pcm.subdata(in: lower..<upper))
      try session.send(JSONEncoder().encode(chunk), toPeers: session.connectedPeers, with: .reliable)
    }
  }

  private func receive(_ data: Data, from peer: MCPeerID) {
    guard data.count <= 1_000_000 else {
      resetIncoming()
      status = "Nearby message exceeded the size limit."
      return
    }
    guard session.connectedPeers.count == 1, session.connectedPeers[0] == peer else {
      resetIncoming()
      status = "Ignored a message from an unpaired device."
      return
    }
    guard let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
      status = "Received an invalid nearby message."
      return
    }
    switch packet.kind {
    case .style:
      guard let style = try? JSONDecoder().decode(StudioStyle.self, from: packet.data),
        let safe = try? style.validated() else {
        status = "The nearby device sent invalid writing settings."
        return
      }
      pendingStyle = safe
      status = "Writing settings are ready. Review and accept them to save."
    case .pcm:
      if incomingID == nil, pendingPCM != nil {
        status = "Review or discard the received recording before receiving another."
        return
      }
      guard packet.count > 0, packet.count <= 74, packet.index >= 0,
        packet.index < packet.count, packet.data.count <= 256 * 1024 else {
        resetIncoming()
        status = "The nearby recording was invalid."
        return
      }
      if incomingID != packet.id {
        guard packet.index == 0 else { return }
        incomingID = packet.id
        incomingCount = packet.count
        incomingNext = 0
        incomingPCM = Data()
        incomingPCM.reserveCapacity(min(packet.count * 256 * 1024, 19_200_000))
      }
      guard incomingCount == packet.count, packet.index == incomingNext,
        incomingPCM.count <= 19_200_000 - packet.data.count else {
        resetIncoming()
        status = "The nearby recording arrived out of order."
        return
      }
      incomingPCM.append(packet.data)
      incomingNext += 1
      if incomingNext == incomingCount {
        pendingPCM = incomingPCM
        resetIncoming()
        status = "Recording received. Confirm before sending it for transcription."
      } else {
        status = "Receiving nearby recording…"
      }
    }
    _ = peer
  }

  private func resetIncoming() {
    incomingID = nil
    incomingCount = 0
    incomingNext = 0
    incomingPCM.removeAll(keepingCapacity: false)
  }

  private struct Packet: Codable {
    enum Kind: String, Codable { case style, pcm }
    let kind: Kind
    let id: UUID
    let index: Int
    let count: Int
    let data: Data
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
    Task { @MainActor [weak self] in
      guard let self, peerID != localPeer, !peers.contains(peerID) else { return }
      peers.append(peerID)
    }
  }

  nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
    Task { @MainActor [weak self] in self?.peers.removeAll { $0 == peerID } }
  }

  nonisolated func advertiser(
    _ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
    withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void
  ) {
    let box = InvitationBox(peer: peerID, invitationHandler)
    Task { @MainActor [weak self] in
      guard let self else { box.handler(false, nil); return }
      guard self.session.connectedPeers.isEmpty, self.connectingPeer == nil,
        self.invitation == nil
      else { box.handler(false, nil); return }
      self.invitation = box
      self.invitationName = peerID.displayName
      self.status = "Review the nearby pairing request."
      self.invitationTimeout?.cancel()
      self.invitationTimeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(30))
        guard let self, self.invitation?.id == box.id else { return }
        self.declineInvitation()
        self.status = "The pairing request expired."
      }
    }
  }

  nonisolated func advertiser(
    _ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error
  ) {
    Task { @MainActor [weak self] in self?.status = error.localizedDescription }
  }

  nonisolated func session(
    _ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState
  ) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      connected = session.connectedPeers
      if connected.count > 1 {
        status = "Multiple peers connected. Closing this session."
        session.disconnect()
        connected = []
        connectingPeer = nil
        return
      }
      switch state {
      case .connected:
        connectingPeer = nil
        status = "Connected securely to \(peerID.displayName)."
      case .connecting: status = "Connecting to \(peerID.displayName)…"
      case .notConnected:
        connectingPeer = nil
        resetIncoming()
        pendingPCM = nil
        pendingStyle = nil
        status = "Nearby device disconnected. Incomplete audio was discarded."
      @unknown default: status = "Nearby connection changed."
      }
    }
  }

  nonisolated func session(
    _ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID
  ) {
    Task { @MainActor [weak self] in self?.receive(data, from: peerID) }
  }

  nonisolated func session(
    _ session: MCSession, didReceive stream: InputStream, withName streamName: String,
    fromPeer peerID: MCPeerID
  ) { stream.close() }

  nonisolated func session(
    _ session: MCSession, didStartReceivingResourceWithName resourceName: String,
    fromPeer peerID: MCPeerID, with progress: Progress
  ) {}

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
        Button("Stop") { link.stop() }.controlSize(.small)
      }
      Text("This device is \(link.displayName). Select a discovered peer to pair.")
        .font(.caption).foregroundStyle(.secondary)
      Text(link.status).font(.footnote).foregroundStyle(.secondary)
      if link.peers.isEmpty && link.connected.isEmpty {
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
        Button("Send writing settings") { try? link.sendStyle(recorder.style) }
          .buttonStyle(.bordered)
        if let style = link.pendingStyle {
          Text("\(style.presets.count) presets and \(style.vocabulary.split(whereSeparator: \.isNewline).count) vocabulary terms are ready to import.")
            .font(.footnote)
          Button("Accept and save settings") { link.acceptStyle(using: recorder) }
            .buttonStyle(.borderedProminent)
        }
        if let pcm = link.pendingPCM {
          Text("Received \(pcm.count / 32_000) seconds of audio. It stays on this device until you accept.")
            .font(.footnote)
          Text(receivedAudioDisclosure)
            .font(.footnote).foregroundStyle(.secondary)
          HStack {
            Button("Send to transcription", systemImage: "checkmark") {
              link.acceptRecording()
            }.buttonStyle(.borderedProminent)
            Button("Discard", role: .destructive) { link.discardRecording() }
              .buttonStyle(.bordered)
          }
        }
        #if os(iOS)
        if recorder.busy {
          Text("Finish the current Yapperly recording before using the remote microphone.")
            .font(.footnote).foregroundStyle(.secondary)
        } else if link.requestingMicrophone {
          HStack {
            Text("Waiting for microphone permission…").font(.footnote)
            Button("Cancel", role: .destructive) { link.cancelRecording() }
              .buttonStyle(.bordered)
          }
        } else {
          HStack {
            Button(link.recording ? "Finish remote recording" : "Start remote microphone") {
              link.recording ? link.finishRemoteRecording() : link.beginRemoteRecording()
            }.buttonStyle(.borderedProminent).disabled(link.connected.isEmpty)
            if link.recording {
              Button("Cancel", role: .destructive) { link.cancelRecording() }.buttonStyle(.bordered)
            }
          }
        }
        #endif
      } else {
        Text("Pairing requests must be accepted on both devices. Connection data is encrypted. No account or cloud service is used.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .onAppear {
      link.start()
      link.onPCM = { recorder.importPCM($0) }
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
    let speech = recorder.options.route.isLocal
      ? "After you accept, Apple Speech transcribes the audio on this device."
      : "After you accept, the audio goes to \(recorder.options.route.provider) for transcription."
    let cleanup = recorder.options.polish
      ? " Cleanup sends the transcript and instructions to \(recorder.options.editor == .google ? "Google" : "your configured compatible provider")."
      : " Cleanup is off."
    return speech + cleanup
  }
}
