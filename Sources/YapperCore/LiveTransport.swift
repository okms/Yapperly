import Foundation

public protocol LiveTransport: Actor {
  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void) async throws
  func open(
    _ options: Options, context: DictationContext?,
    update: @escaping @Sendable (Transcript) -> Void
  ) async throws
  func write(_ pcm: Data) async throws
  func finish() async throws -> String
  func close() async
}

public extension LiveTransport {
  func open(
    _ options: Options, context: DictationContext?,
    update: @escaping @Sendable (Transcript) -> Void
  ) async throws {
    try await open(options, update: update)
  }
}

extension StreamSession: LiveTransport {}

extension Client {
  public static func live(_ route: Route, key: String) throws -> any LiveTransport {
    switch route {
    case .live: try StreamSession(key: key)
    case .openAILive: try OpenAILive(key: key)
    case .deepgramLive, .xaiLive: try OtherLive(key: key)
    default: throw Problem("Choose a Live provider for streaming.")
    }
  }
}
