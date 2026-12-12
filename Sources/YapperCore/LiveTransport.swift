import Foundation

public protocol LiveTransport: Actor {
  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void) async throws
  func write(_ pcm: Data) async throws
  func finish() async throws -> String
  func close() async
}

extension StreamSession: LiveTransport {}
