@preconcurrency import AVFoundation
import Security
import SwiftUI
import YapperCore

enum Vault {
  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Yapperly") + ".provider",
    ]
  }
  // A readiness check must never fetch key material or display a Keychain authorization dialog.
  static func contains(_ account: String) -> Bool {
    var q = query(account)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
  }
  static func read(_ account: String) throws -> String {
    var q = query(account)
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return "" }
    guard status == errSecSuccess, let bytes = item as? Data else {
      throw Problem("Keychain access failed (\(status)).")
    }
    return String(decoding: bytes, as: UTF8.self)
  }
  static func save(_ value: String, for account: String) throws {
    var q = query(account)
    let data = value.trimmingCharacters(in: .whitespacesAndNewlines)
    #if os(iOS)
      // Revoke the entire keyboard bundle, including older single-profile formats.
      UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
      if Bridge.hasPublishedKeyboard {
        try Bridge.clearProvider()
      }
    #endif
    if data.isEmpty {
      let status = SecItemDelete(q as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Problem("Keychain deletion failed.")
      }
      return
    }
    let attr = [kSecValueData as String: Data(data.utf8)]
    var status = SecItemUpdate(q as CFDictionary, attr as CFDictionary)
    if status == errSecItemNotFound {
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q.merge(attr) { _, new in new }
      status = SecItemAdd(q as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("Keychain write failed (\(status)).") }
  }
}

@MainActor
final class Microphone {
  private var engine: AVAudioEngine?
  private var pipe: AsyncThrowingStream<Frame, Error>.Continuation?
  #if os(iOS)
    private nonisolated static let audioQueue = DispatchQueue(label: "yapperly.audio.session", qos: .userInteractive)
    private struct StartedEngine: @unchecked Sendable {
      let engine: AVAudioEngine
      let frames: AsyncThrowingStream<Frame, Error>
      let sink: AsyncThrowingStream<Frame, Error>.Continuation
    }
  #endif

  func start(onLevel: @escaping @Sendable (Float) -> Void = { _ in }) throws
    -> AsyncThrowingStream<Frame, Error>
  {
    let preferredOrder = AudioInput.order
    let (engine, frames, sink) = try Self.makeEngine(preferredOrder: preferredOrder, onLevel: onLevel)
    self.engine = engine
    pipe = sink
    return frames
  }

  /// Configures AVAudioSession and starts AVAudioEngine off the main thread on iOS so UI
  /// animations stay fluid and Live WebSocket handshakes can overlap with microphone startup.
  func startAsync(onLevel: @escaping @Sendable (Float) -> Void = { _ in }) async throws
    -> AsyncThrowingStream<Frame, Error>
  {
    #if os(iOS)
      let preferredOrder = AudioInput.order
      let started: StartedEngine =
        try await withCheckedThrowingContinuation { continuation in
          Self.audioQueue.async {
            do {
              let (engine, frames, sink) = try Self.makeEngine(
                preferredOrder: preferredOrder, onLevel: onLevel)
              continuation.resume(returning: StartedEngine(engine: engine, frames: frames, sink: sink))
            } catch {
              continuation.resume(throwing: error)
            }
          }
        }
      if Task.isCancelled {
        Self.teardown(engine: started.engine, sink: started.sink)
        throw CancellationError()
      }
      self.engine = started.engine
      self.pipe = started.sink
      return started.frames
    #else
      return try start(onLevel: onLevel)
    #endif
  }

  private nonisolated static func makeEngine(
    preferredOrder: [String], onLevel: @escaping @Sendable (Float) -> Void
  ) throws -> (AVAudioEngine, AsyncThrowingStream<Frame, Error>, AsyncThrowingStream<Frame, Error>.Continuation) {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
      // Set preferred input and IO buffer duration BEFORE setActive(true) to avoid a second route reconfiguration.
      if !preferredOrder.isEmpty, let inputs = session.availableInputs,
        let uid = InputPriority.first(preferredOrder, available: Set(inputs.map(\.uid))),
        let match = inputs.first(where: { $0.uid == uid })
      {
        try session.setPreferredInput(match)
      } else {
        try session.setPreferredInput(nil)
      }
      try? session.setPreferredIOBufferDuration(0.04)
      try session.setActive(true)
    #endif
    let engine = AVAudioEngine()
    let input = engine.inputNode
    #if os(macOS)
      try MainActor.assumeIsolated { try AudioInput.configure(input) }
    #endif
    let format = input.outputFormat(forBus: 0)
    let resampler = try Resampler(format)
    let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(400))
    Self.attach(input, format, resampler, sink, onLevel)
    engine.prepare()
    try engine.start()
    return (engine, frames, sink)
  }

  private nonisolated static func attach(
    _ input: AVAudioInputNode, _ format: AVAudioFormat, _ resampler: Resampler,
    _ sink: AsyncThrowingStream<Frame, Error>.Continuation, _ onLevel: @escaping @Sendable (Float) -> Void
  ) {
    // 2048 samples (~42.7 ms at 48 kHz) halves first-frame capture latency compared to 4096.
    input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
      do {
        let frame = try resampler.convert(buffer)
        if !frame.pcm.isEmpty { onLevel(frame.level) }
        if case .dropped = sink.yield(frame) {
          sink.finish(throwing: Problem("Network too slow for live dictation."))
        }
      } catch { sink.finish(throwing: error) }
    }
  }

  private nonisolated static func teardown(
    engine: AVAudioEngine?, sink: AsyncThrowingStream<Frame, Error>.Continuation?
  ) {
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    sink?.finish()
    #if os(iOS)
      Self.audioQueue.async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    #endif
  }

  func stop() {
    let activeEngine = engine
    let activeSink = pipe
    engine = nil
    pipe = nil
    guard activeEngine != nil || activeSink != nil else { return }
    Self.teardown(engine: activeEngine, sink: activeSink)
  }
}

@discardableResult
@MainActor func copyText(_ value: String) -> Bool {
  #if os(iOS)
    UIPasteboard.general.string = value
    return true
  #else
    let board = NSPasteboard.general
    board.clearContents()
    return board.setString(value, forType: .string) && board.string(forType: .string) == value
  #endif
}
