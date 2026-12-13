#if os(macOS)
  import Darwin

  /// Same-user local control channel. Closing the socket also cancels an idle hold.
  @MainActor public final class BtfoClient {
    public static let shared = BtfoClient()
    public enum Capture { case dictation, meeting }

    public nonisolated static func isAirPods(model: String, manufacturer: String, name: String)
      -> Bool
    {
      model.lowercased().contains("airpods")
        || (["apple", "apple inc."].contains(manufacturer.lowercased())
          && name.lowercased().contains("airpods"))
    }

    private var active = Set<Capture>()
    private var device: UInt32?
    private var preparing = false
    private var retryAfter = ContinuousClock.now
    private var generation: UInt64 = 0
    private var fd: Int32 = -1
    private let timeout: Duration
    private let path: String

    private init() {
      var directory = [CChar](repeating: 0, count: Int(PATH_MAX))
      let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &directory, directory.count)
      let root = directory.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
      path =
        count > 1 && count <= directory.count
        ? root + (root.hasSuffix("/") ? "" : "/") + "btfo.sock" : ""
      timeout = .milliseconds(2700)
    }

    init(path: String, timeout: Duration) {
      self.path = path
      self.timeout = timeout
    }

    var connected: Bool {
      guard fd >= 0 else { return false }
      var byte: UInt8 = 0
      return recv(fd, &byte, 1, MSG_PEEK) == -1 && errno == EAGAIN
    }

    private func open() -> Bool {
      var address = sockaddr_un()
      let bytes = Array(path.utf8) + [0]
      guard !path.isEmpty, bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        return false
      }
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
      fd = socket(AF_UNIX, SOCK_STREAM, 0)
      var one: Int32 = 1
      var uid: uid_t = 0
      var gid: gid_t = 0
      guard fd >= 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
          == 0,
        withUnsafePointer(
          to: &address,
          { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
              connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
          }) == 0, getpeereid(fd, &uid, &gid) == 0, uid == geteuid()
      else {
        close()
        return false
      }
      return true
    }

    private func write(_ line: String) -> Bool {
      let bytes = Array(line.utf8)
      return bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) == $0.count }
    }

    /// A warm connection is reused until btfo closes it at idle expiry.
    public func begin(_ capture: Capture, input: UInt32, minutes: Int) async {
      guard !Task.isCancelled, (1...60).contains(minutes), ContinuousClock.now >= retryAfter else {
        return
      }
      if !active.isEmpty {
        guard device == input else { return }
        active.insert(capture)
        while preparing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        return
      }
      let reuse = device == input && connected
      if !reuse {
        close()
        guard open() else { return }
      }
      device = input
      active.insert(capture)
      preparing = true
      let attempt = generation
      let deadline = ContinuousClock.now + timeout
      let line = "prepare \(input) \(minutes)\n"
      var reply = await request(line, attempt, deadline)
      // Idle expiry can close a warm socket after the peek. Retry once within the same budget.
      if reuse, reply == .closed, attempt == generation, !Task.isCancelled, .now < deadline {
        Darwin.close(fd)
        fd = -1
        guard open() else {
          close()
          return
        }
        reply = await request(line, attempt, deadline)
      }
      guard attempt == generation else { return }
      preparing = false
      if reply != .ready { close() }
    }

    private enum Reply { case ready, closed, failed }

    private func request(_ line: String, _ attempt: UInt64, _ deadline: ContinuousClock.Instant)
      async -> Reply
    {
      guard write(line) else { return .closed }
      for (index, expected) in "ready\n".utf8.enumerated() {
        var byte: UInt8 = 0
        while true {
          guard !Task.isCancelled, attempt == generation else { return .failed }
          guard ContinuousClock.now < deadline else {
            retryAfter = .now + .seconds(15)
            return .failed
          }
          let count = recv(fd, &byte, 1, 0)
          if count == 1 { break }
          if index == 0 && (count == 0 || errno == ECONNRESET) { return .closed }
          if count == -1 && errno == EINTR { continue }
          guard count == -1, errno == EAGAIN else { return .failed }
          try? await Task.sleep(for: .milliseconds(10))
        }
        guard byte == expected else { return .failed }
      }
      return .ready
    }

    public func end(_ capture: Capture) {
      guard active.remove(capture) != nil, active.isEmpty else { return }
      if preparing || !write("end\n") { close() }
    }

    public func close() {
      active.removeAll()
      device = nil
      preparing = false
      generation &+= 1
      if fd >= 0 {
        Darwin.close(fd)
        fd = -1
      }
    }
  }
#endif
