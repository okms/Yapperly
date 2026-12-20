import CryptoKit
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Moves model files from the network into temporary files. A transfer may outlive the call that
/// started it, and the process: an implementation can keep downloading while the app is suspended
/// and keep a finished file until someone asks for it.
public protocol ModelTransfers: Sendable {
  /// Downloads `url` and returns a temporary file that the caller owns. Joins a transfer of the
  /// same URL that is still running, returns one that finished unattended, and continues one that
  /// was interrupted. `received` gets the bytes written so far. Cancelling stops the transfer.
  func fetch(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL
  /// Stops transfers of these URLs and deletes what they left behind.
  func discard(_ urls: [URL]) async
  /// The URLs among `urls` whose transfer is running, or has finished, with nobody waiting for it.
  func unattended(among urls: [URL]) async -> [URL]
  /// Bytes of `urls` already on this device in the transfers' hands: files that finished with
  /// nobody waiting, and what running transfers have received.
  func bytesInHand(among urls: [URL]) async -> Int64
}

/// A plain download closure as `ModelTransfers`. Nothing outlives a call.
struct ClosureTransfers: ModelTransfers {
  let body: LocalModelDownloader.Fetch

  func fetch(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL {
    try await body(url, received)
  }
  func discard(_ urls: [URL]) async {}
  func unattended(among urls: [URL]) async -> [URL] { [] }
  func bytesInHand(among urls: [URL]) async -> Int64 { 0 }
}

/// `ModelTransfers` on one long-lived `URLSession`. With a background configuration the system
/// keeps downloading while the app is suspended, and this class keeps what finishes until the next
/// `fetch` of the same URL. A failed transfer leaves resume data, and the next `fetch` continues
/// from it. Both are files in `directory`, so they survive a relaunch.
public final class SessionTransfers: NSObject, ModelTransfers, URLSessionDownloadDelegate,
  @unchecked Sendable
{
  private struct Waiter {
    let id: Int
    let continuation: CheckedContinuation<URL, Error>
    let received: @Sendable (Int64) -> Void
  }

  // `lock` guards every stored property below.
  private let lock = NSLock()
  private let configuration: URLSessionConfiguration
  private let directory: URL
  private var session: URLSession?
  private var waiters: [URL: Waiter] = [:]
  private var nextWaiter = 0
  /// Fetches that were cancelled before they registered.
  private var cancelledEarly: Set<Int> = []
  /// What went wrong with a finished task, by task identifier, until its completion arrives.
  private var failures: [Int: Error] = [:]
  private var backgroundCompletion: (@Sendable () -> Void)?

  public init(configuration: URLSessionConfiguration, directory: URL) {
    self.configuration = configuration
    self.directory = directory
    super.init()
    // A file handed to a caller that did not live to place it.
    let left = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in left where name.hasSuffix(".handed") {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  /// Creates the session now, so the system can deliver what finished while the app was not
  /// running. `fetch`, `discard` and `unattended` create it on demand.
  public func connect() { _ = activeSession() }

  /// For `application(_:handleEventsForBackgroundURLSession:completionHandler:)`: `completion`
  /// runs on the main queue once the system has delivered every waiting event.
  public func finishBackgroundEvents(_ completion: @escaping @Sendable () -> Void) {
    lock.withLock { backgroundCompletion = completion }
    connect()
  }

  /// Stops everything and releases the session. The instance cannot be used afterwards.
  public func close() {
    let session = lock.withLock { () -> URLSession? in
      defer { self.session = nil }
      return self.session
    }
    session?.invalidateAndCancel()
  }

  // MARK: ModelTransfers

  public func fetch(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL {
    try Task.checkCancellation()
    let id = lock.withLock { () -> Int in
      nextWaiter += 1
      return nextWaiter
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        begin(url, Waiter(id: id, continuation: continuation, received: received))
      }
    } onCancel: {
      abandon(url, waiter: id)
    }
  }

  public func discard(_ urls: [URL]) async {
    let wanted = Set(urls)
    let session = activeSession()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      session.getAllTasks { tasks in
        for task in tasks where Self.url(of: task).map(wanted.contains) == true { task.cancel() }
        continuation.resume()
      }
    }
    for url in urls {
      try? FileManager.default.removeItem(at: heldFile(for: url))
      try? FileManager.default.removeItem(at: resumeFile(for: url))
    }
  }

  public func unattended(among urls: [URL]) async -> [URL] {
    let session = activeSession()
    let running: Set<URL> = await withCheckedContinuation { continuation in
      session.getAllTasks { tasks in
        continuation.resume(returning: Set(tasks.filter(Self.isLive).compactMap(Self.url(of:))))
      }
    }
    let attended = lock.withLock { Set(waiters.keys) }
    return urls.filter { url in
      !attended.contains(url)
        && (running.contains(url) || FileManager.default.fileExists(atPath: heldFile(for: url).path))
    }
  }

  public func bytesInHand(among urls: [URL]) async -> Int64 {
    let wanted = Set(urls)
    let session = activeSession()
    let received: Int64 = await withCheckedContinuation { continuation in
      session.getAllTasks { tasks in
        let live = tasks.filter { Self.isLive($0) && Self.url(of: $0).map(wanted.contains) == true }
        continuation.resume(returning: live.reduce(0) { $0 + max(0, $1.countOfBytesReceived) })
      }
    }
    let held = urls.reduce(Int64(0)) { total, url in
      let attributes = try? FileManager.default.attributesOfItem(atPath: heldFile(for: url).path)
      return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
    }
    return received + held
  }

  // MARK: Files

  /// A finished download that nobody has collected yet.
  func heldFile(for url: URL) -> URL {
    directory.appendingPathComponent(Self.key(for: url) + ".done")
  }

  /// What `URLSession` needs to continue an interrupted download of `url`.
  func resumeFile(for url: URL) -> URL {
    directory.appendingPathComponent(Self.key(for: url) + ".resume")
  }

  /// Creates the folder and keeps it out of backups: what is in it is on its way, or can be
  /// downloaded again.
  private func prepareDirectory() throws {
    var folder = directory
    guard !FileManager.default.fileExists(atPath: folder.path) else { return }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #if canImport(Darwin)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? folder.setResourceValues(values)
    #endif
  }

  private static func key(for url: URL) -> String {
    SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static func url(of task: URLSessionTask) -> URL? {
    task.taskDescription.flatMap(URL.init(string:)) ?? task.originalRequest?.url
  }

  private static func isLive(_ task: URLSessionTask) -> Bool {
    task.state == .running || task.state == .suspended
  }

  // MARK: Starting and stopping

  private func activeSession() -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let session { return session }
    let created = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    session = created
    return created
  }

  private func begin(_ url: URL, _ waiter: Waiter) {
    lock.lock()
    if cancelledEarly.remove(waiter.id) != nil {
      lock.unlock()
      waiter.continuation.resume(throwing: CancellationError())
      return
    }
    if waiters[url] != nil {
      lock.unlock()
      waiter.continuation.resume(throwing: Problem("This file is already downloading."))
      return
    }
    waiters[url] = waiter
    lock.unlock()

    if handOver(url) { return }
    let session = activeSession()
    // The completion runs on the delegate queue, in order with the delegate calls below.
    session.getAllTasks { [self] tasks in
      if let live = tasks.first(where: { Self.isLive($0) && Self.url(of: $0) == url }) {
        // Started by an earlier call or an earlier launch. Its delegate calls find the waiter.
        live.resume()
        return
      }
      // It may have finished between the first look and this one.
      if handOver(url) { return }
      guard lock.withLock({ waiters[url]?.id == waiter.id }) else { return }
      let task: URLSessionDownloadTask
      // Resume data is used once. If it turns out stale, the next attempt starts from zero.
      if let data = try? Data(contentsOf: resumeFile(for: url)) {
        try? FileManager.default.removeItem(at: resumeFile(for: url))
        task = session.downloadTask(withResumeData: data)
      } else {
        task = session.downloadTask(with: url)
      }
      task.taskDescription = url.absoluteString
      task.resume()
    }
  }

  /// Gives a held file to the waiter for `url`. False when there is no held file or no waiter.
  private func handOver(_ url: URL) -> Bool {
    let held = heldFile(for: url)
    lock.lock()
    guard let waiter = waiters[url], FileManager.default.fileExists(atPath: held.path) else {
      lock.unlock()
      return false
    }
    waiters[url] = nil
    // Same folder, so this is a rename, also for a file of hundreds of megabytes.
    let handed = directory.appendingPathComponent(UUID().uuidString + ".handed")
    let moved = Result { try FileManager.default.moveItem(at: held, to: handed) }
    lock.unlock()
    switch moved {
    case .success: waiter.continuation.resume(returning: handed)
    case .failure(let error): waiter.continuation.resume(throwing: error)
    }
    return true
  }

  private func fail(_ url: URL, with error: Error) {
    let waiter = lock.withLock { waiters.removeValue(forKey: url) }
    waiter?.continuation.resume(throwing: error)
  }

  private func abandon(_ url: URL, waiter id: Int) {
    lock.lock()
    guard waiters[url]?.id == id, let waiter = waiters.removeValue(forKey: url) else {
      // Not registered yet: `begin` will see the mark. Already answered: nothing to stop.
      cancelledEarly.insert(id)
      lock.unlock()
      return
    }
    let session = self.session
    lock.unlock()
    waiter.continuation.resume(throwing: CancellationError())
    session?.getAllTasks { tasks in
      for task in tasks where Self.url(of: task) == url { task.cancel() }
    }
  }

  // MARK: URLSessionDownloadDelegate

  public func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard let url = Self.url(of: downloadTask) else { return }
    let received = lock.withLock { waiters[url]?.received }
    received?(totalBytesWritten)
  }

  public func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    // The file at `location` is gone when this returns, so it is kept here, waiter or not.
    guard let url = Self.url(of: downloadTask) else { return }
    do {
      guard let response = downloadTask.response as? HTTPURLResponse else {
        throw Problem("The model server sent an invalid response.")
      }
      guard (200..<300).contains(response.statusCode) else {
        throw Problem("The model server answered with status \(response.statusCode).")
      }
      try prepareDirectory()
      let held = heldFile(for: url)
      try? FileManager.default.removeItem(at: held)
      try FileManager.default.moveItem(at: location, to: held)
    } catch {
      lock.withLock { failures[downloadTask.taskIdentifier] = error }
    }
  }

  public func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
  ) {
    let failure = lock.withLock { failures.removeValue(forKey: task.taskIdentifier) }
    guard let url = Self.url(of: task) else { return }
    if let error {
      let nsError = error as NSError
      if let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
        try? prepareDirectory()
        try? data.write(to: resumeFile(for: url))
      }
      let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
      fail(url, with: cancelled ? CancellationError() : error)
    } else if let failure {
      fail(url, with: failure)
    } else {
      // Without a waiter the file stays held for the next `fetch`.
      _ = handOver(url)
    }
  }

  #if os(iOS)
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
      let completion = lock.withLock { () -> (@Sendable () -> Void)? in
        defer { backgroundCompletion = nil }
        return backgroundCompletion
      }
      if let completion { DispatchQueue.main.async(execute: completion) }
    }
  #endif
}
