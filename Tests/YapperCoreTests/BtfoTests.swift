#if os(macOS)
  import Darwin
  import Foundation
  import Testing
  @testable import YapperCore

  @MainActor private final class Server {
    let path = "/tmp/yp-\(UUID().uuidString).sock"
    let listener: Int32
    init() throws {
      listener = socket(AF_UNIX, SOCK_STREAM, 0)
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
      let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      try #require(bound == 0 && listen(listener, 4) == 0)
      try #require(fcntl(listener, F_SETFL, O_NONBLOCK) == 0)
    }
    func accepted() async throws -> Int32 {
      let deadline = ContinuousClock.now + .seconds(2)
      var peer: Int32 = -1
      while peer < 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
        peer = accept(listener, nil, nil)
      }
      try #require(peer >= 0)
      try await waitForMessage(peer)
      return peer
    }
    func stop() {
      close(listener)
      unlink(path)
    }
  }

  private func waitForMessage(_ peer: Int32) async throws {
    var byte: UInt8 = 0
    let deadline = ContinuousClock.now + .seconds(1)
    while recv(peer, &byte, 1, MSG_DONTWAIT | MSG_PEEK) < 0 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func message(_ peer: Int32) -> String {
    var bytes = [UInt8](repeating: 0, count: 64)
    let count = recv(peer, &bytes, 64, MSG_DONTWAIT)
    return String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
  }

  @Test @MainActor func btfoReusesThenReconnectsAfterIdleExpiry() async throws {
    let server = try Server()
    defer { server.stop() }
    let client = BtfoClient(path: server.path, timeout: .seconds(2))
    for _ in 0..<2 {
      let take = Task { await client.begin(.dictation, input: 42, minutes: 5) }
      let peer = try await server.accepted()
      defer { close(peer) }
      #expect(message(peer) == "prepare 42 5\n")
      try #require(send(peer, "rea", 3, 0) == 3)
      try await Task.sleep(for: .milliseconds(15))
      try #require(send(peer, "dy\n", 3, 0) == 3)
      await take.value
      await client.begin(.meeting, input: 42, minutes: 5)
      client.end(.dictation)
      #expect(message(peer).isEmpty)
      client.end(.meeting)
      #expect(message(peer) == "end\n")
      let again = Task { await client.begin(.dictation, input: 42, minutes: 10) }
      try await waitForMessage(peer)
      #expect(message(peer) == "prepare 42 10\n")
      try #require(send(peer, "ready\n", 6, 0) == 6)
      await again.value
      client.end(.dictation)
      #expect(message(peer) == "end\n")
      // Closing the peer simulates the helper expiring the idle hold.
    }
  }

  @Test @MainActor func btfoFallsBackAndSurvivesHelperExit() async throws {
    let server = try Server()
    defer { server.stop() }
    let client = BtfoClient(path: server.path, timeout: .milliseconds(300))
    for minutes in [0, 61] {
      await client.begin(.dictation, input: 42, minutes: minutes)
      #expect(accept(server.listener, nil, nil) == -1)
    }
    for reply in ["unavailable\n", "ready\n", ""] {
      let take = Task { await client.begin(.dictation, input: 42, minutes: 5) }
      let peer = try await server.accepted()
      #expect(message(peer) == "prepare 42 5\n")
      if !reply.isEmpty { _ = send(peer, reply, reply.utf8.count, 0) }
      await take.value
      #expect(client.connected == (reply == "ready\n"))
      close(peer)
      client.end(.dictation)  // A dead helper must never raise SIGPIPE.
      #expect(!client.connected)
    }
    await client.begin(.dictation, input: 42, minutes: 5)
    #expect(accept(server.listener, nil, nil) == -1)  // Cooldown after the silent reply.
  }

  @Test @MainActor func btfoExpiryDuringPrepareAndDeviceChange() async throws {
    let server = try Server()
    defer { server.stop() }
    let client = BtfoClient(path: server.path, timeout: .seconds(2))
    defer { client.close() }
    var prior: Int32 = -1
    defer { if prior >= 0 { close(prior) } }
    for input: UInt32 in [42, 43] {
      let take = Task { await client.begin(.dictation, input: input, minutes: 1) }
      let peer = try await server.accepted()
      #expect(message(peer) == "prepare \(input) 1\n")
      try #require(send(peer, "ready\n", 6, 0) == 6)
      await take.value
      client.end(.dictation)
      #expect(message(peer) == "end\n")
      let next = Task { await client.begin(.dictation, input: input, minutes: 60) }
      try await waitForMessage(peer)
      #expect(message(peer) == "prepare \(input) 60\n")
      close(peer)  // Expiry won the race with the new request.
      let fresh = try await server.accepted()
      if prior >= 0 { close(prior) }
      prior = fresh
      #expect(message(fresh) == "prepare \(input) 60\n")
      try #require(send(fresh, "ready\n", 6, 0) == 6)
      await next.value
      client.end(.dictation)
      #expect(message(fresh) == "end\n")
    }
  }

  @Test @MainActor func btfoCancelThenRetake() async throws {
    let server = try Server()
    defer { server.stop() }
    let client = BtfoClient(path: server.path, timeout: .seconds(2))
    let first = Task { await client.begin(.dictation, input: 42, minutes: 5) }
    let old = try await server.accepted()
    defer { close(old) }
    client.end(.dictation)
    let second = Task { await client.begin(.dictation, input: 42, minutes: 5) }
    let peer = try await server.accepted()
    defer { close(peer) }
    try #require(send(peer, "ready\n", 6, 0) == 6)
    await first.value
    await second.value
    #expect(message(peer) == "prepare 42 5\n")
    client.end(.dictation)
    #expect(message(peer) == "end\n")
    client.close()
  }
  @Test @MainActor func btfoMissingHelperAndIdentification() async {
    let client = BtfoClient(path: "/tmp/yp-\(UUID().uuidString).sock", timeout: .seconds(2))
    await client.begin(.dictation, input: 42, minutes: 5)
    #expect(!client.connected)
    #expect(BtfoClient.isAirPods(model: "AirPods Pro", manufacturer: "", name: "Headset"))
    #expect(BtfoClient.isAirPods(model: "", manufacturer: "Apple Inc.", name: "My AirPods"))
    #expect(!BtfoClient.isAirPods(model: "", manufacturer: "Example", name: "AirPods"))
    #expect(!BtfoClient.isAirPods(model: "Beats", manufacturer: "Apple", name: "Headset"))
  }
#endif
