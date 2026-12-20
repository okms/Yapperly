import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Downloads the files a model still lacks, verifies each one and installs the model.
public struct LocalModelDownloader: Sendable {
  /// Downloads one URL to a temporary file and returns that file. `received` is called with the
  /// number of bytes written so far for this file. Throws on a network error or a non-2xx status.
  public typealias Fetch = @Sendable (
    _ url: URL, _ received: @escaping @Sendable (Int64) -> Void
  ) async throws -> URL

  private let store: LocalModelStore
  private let fetch: Fetch
  private let freeBytes: @Sendable (URL) -> Int64?

  public init(
    store: LocalModelStore,
    fetch: @escaping Fetch = LocalModelDownloader.download,
    freeBytes: @escaping @Sendable (URL) -> Int64? = LocalModelDownloader.freeBytes
  ) {
    self.store = store
    self.fetch = fetch
    self.freeBytes = freeBytes
  }

  /// Downloads every missing file in catalog order, one at a time, then marks the model installed.
  /// `progress` receives the fraction of the model's total bytes that is on disk or downloaded so far, 0...1.
  public func install(
    _ model: LocalModel, progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws {
    if store.state(of: model) == .installed {
      progress(1)
      return
    }
    let missing = store.missingFiles(of: model)
    let needed = missing.reduce(Int64(0)) { $0 + $1.bytes }
    if let free = freeBytes(store.root), free < needed + 100_000_000 {
      let megabytes = max(1, (needed + 999_999) / 1_000_000)
      throw Problem("Not enough free space to download \(model.title). It needs \(megabytes) MB.")
    }
    let total = model.bytes
    let reporter = ProgressReporter(progress)
    var onDisk = total - needed
    reporter.report(total > 0 ? Double(onDisk) / Double(total) : 1)
    for file in missing {
      try Task.checkCancellation()
      let base = onDisk
      let temporary = try await fetch(model.url(for: file)) { received in
        guard total > 0 else { return }
        reporter.report(Double(base + received) / Double(total))
      }
      try store.place(temporary, as: file, of: model)
      onDisk += file.bytes
      if total > 0 {
        reporter.report(Double(onDisk) / Double(total))
      }
    }
    try store.markInstalled(model)
    reporter.report(1)
  }

  /// The default `Fetch`, built on URLSession.
  public static let download: Fetch = { url, received in
    try await downloadTask(for: url, received: received, configuration: downloadConfiguration())
  }

  /// Free space available for important usage on the volume holding `url`, or nil when unknown.
  public static let freeBytes: @Sendable (URL) -> Int64? = { url in
    #if canImport(Darwin)
      let fileManager = FileManager.default
      var probe = url
      while !fileManager.fileExists(atPath: probe.path) {
        let parent = probe.deletingLastPathComponent()
        if parent.path == probe.path { break }
        probe = parent
      }
      guard
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      else { return nil }
      return values.volumeAvailableCapacityForImportantUsage
    #else
      _ = url
      return nil
    #endif
  }

  static func downloadTask(
    for url: URL,
    received: @escaping @Sendable (Int64) -> Void,
    configuration: URLSessionConfiguration
  ) async throws -> URL {
    if Task.isCancelled { throw CancellationError() }
    let delegate = ModelDownloadDelegate(received: received)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        delegate.start(configuration: configuration, url: url, continuation: continuation)
      }
    } onCancel: {
      delegate.cancel()
    }
  }

  static func downloadConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.default
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 6 * 60 * 60
    #if canImport(Darwin)
      // Offline, fail with the system's message. Waiting would sit at 0 % for hours.
      configuration.waitsForConnectivity = false
      configuration.allowsExpensiveNetworkAccess = true
    #endif
    return configuration
  }
}

/// Serializes progress callbacks behind a lock so reported fractions never decrease.
private final class ProgressReporter: @unchecked Sendable {
  // `lock` guards `last` and keeps `emit` calls in order.
  private let lock = NSLock()
  private let emit: @Sendable (Double) -> Void
  private var last: Double = -1

  init(_ emit: @escaping @Sendable (Double) -> Void) {
    self.emit = emit
  }

  func report(_ fraction: Double) {
    let value = min(max(fraction, 0), 1)
    lock.lock()
    defer { lock.unlock() }
    guard value >= last else { return }
    last = value
    emit(value)
  }
}

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  // `lock` guards every stored property below, including the continuation and stored result.
  private let lock = NSLock()
  private let received: @Sendable (Int64) -> Void
  private var session: URLSession?
  private var task: URLSessionDownloadTask?
  private var continuation: CheckedContinuation<URL, Error>?
  private var result: Result<URL, Error>?
  private var finished = false
  private var cancelled = false

  init(received: @escaping @Sendable (Int64) -> Void) {
    self.received = received
    super.init()
  }

  func start(
    configuration: URLSessionConfiguration,
    url: URL,
    continuation: CheckedContinuation<URL, Error>
  ) {
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    let task = session.downloadTask(with: url)
    lock.lock()
    self.session = session
    self.task = task
    if cancelled {
      finished = true
      self.session = nil
      self.task = nil
      lock.unlock()
      task.cancel()
      session.invalidateAndCancel()
      continuation.resume(throwing: CancellationError())
      return
    }
    self.continuation = continuation
    task.resume()
    lock.unlock()
  }

  func cancel() {
    lock.lock()
    cancelled = true
    if finished {
      lock.unlock()
      return
    }
    finished = true
    let task = self.task
    let session = self.session
    let continuation = self.continuation
    let stored = result
    self.task = nil
    self.session = nil
    self.continuation = nil
    self.result = nil
    lock.unlock()
    if case .success(let url) = stored { try? FileManager.default.removeItem(at: url) }
    task?.cancel()
    session?.invalidateAndCancel()
    continuation?.resume(throwing: CancellationError())
  }

  private func store(_ result: Result<URL, Error>) {
    lock.lock()
    if finished {
      lock.unlock()
      if case .success(let url) = result { try? FileManager.default.removeItem(at: url) }
      return
    }
    self.result = result
    lock.unlock()
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    lock.lock()
    let active = !finished && !cancelled
    lock.unlock()
    if active { received(totalBytesWritten) }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let response = downloadTask.response as? HTTPURLResponse else {
      store(.failure(Problem("The model server sent an invalid response.")))
      return
    }
    guard (200..<300).contains(response.statusCode) else {
      store(.failure(Problem("The model server answered with status \(response.statusCode).")))
      return
    }
    do {
      let destination = FileManager.default.temporaryDirectory
        .appendingPathComponent("yapperly-model-\(UUID().uuidString)")
      try FileManager.default.moveItem(at: location, to: destination)
      store(.success(destination))
    } catch {
      store(.failure(error))
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
  ) {
    lock.lock()
    if finished {
      lock.unlock()
      return
    }
    finished = true
    let continuation = self.continuation
    let stored = result
    let wasCancelled = cancelled
    let activeSession = self.session
    self.continuation = nil
    self.result = nil
    self.session = nil
    self.task = nil
    lock.unlock()

    let outcome: Result<URL, Error>
    if wasCancelled || (error as? URLError)?.code == .cancelled {
      if case .success(let url) = stored { try? FileManager.default.removeItem(at: url) }
      outcome = .failure(CancellationError())
    } else if let error {
      if case .success(let url) = stored { try? FileManager.default.removeItem(at: url) }
      outcome = .failure(error)
    } else if let stored {
      outcome = stored
    } else {
      outcome = .failure(Problem("The model download failed."))
    }
    activeSession?.invalidateAndCancel()
    continuation?.resume(with: outcome)
  }
}
