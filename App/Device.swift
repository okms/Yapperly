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
  func start(onLevel: @escaping @Sendable (Float) -> Void = { _ in }) throws
    -> AsyncThrowingStream<Frame, Error>
  {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
      try session.setActive(true)
      try session.setPreferredInput(nil)
    #endif
    let engine = AVAudioEngine()
    let input = engine.inputNode
    try AudioInput.configure(input)
    let format = input.outputFormat(forBus: 0)
    let resampler = try Resampler(format)
    let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(400))
    self.engine = engine
    pipe = sink
    Self.attach(input, format, resampler, sink, onLevel)
    engine.prepare()
    try engine.start()
    return frames
  }
  private nonisolated static func attach(
    _ input: AVAudioInputNode, _ format: AVAudioFormat, _ resampler: Resampler,
    _ sink: AsyncThrowingStream<Frame, Error>.Continuation, _ onLevel: @escaping @Sendable (Float) -> Void
  ) {
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
      do {
        let frame = try resampler.convert(buffer)
        if !frame.pcm.isEmpty { onLevel(frame.level) }
        if case .dropped = sink.yield(frame) {
          sink.finish(throwing: Problem("Network too slow for live dictation."))
        }
      } catch { sink.finish(throwing: error) }
    }
  }
  func stop() {
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
    pipe?.finish()
    pipe = nil
    #if os(iOS)
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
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
