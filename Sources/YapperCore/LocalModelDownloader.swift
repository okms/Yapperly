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
  private let transfers: any ModelTransfers
  private let freeBytes: @Sendable (URL) -> Int64?

  /// Downloads with `transfers`. By default that is a `URLSession` that runs while the app does,
  /// and keeps what an interrupted download needs to continue under the store's root.
  public init(
    store: LocalModelStore,
    transfers: (any ModelTransfers)? = nil,
    freeBytes: @escaping @Sendable (URL) -> Int64? = LocalModelDownloader.freeBytes
  ) {
    self.store = store
    self.transfers =
      transfers
      ?? SessionTransfers(
        configuration: Self.downloadConfiguration(), directory: Self.transferDirectory(in: store))
    self.freeBytes = freeBytes
  }

  /// Downloads with a plain closure. Nothing outlives a call.
  public init(
    store: LocalModelStore,
    fetch: @escaping Fetch,
    freeBytes: @escaping @Sendable (URL) -> Int64? = LocalModelDownloader.freeBytes
  ) {
    self.init(store: store, transfers: ClosureTransfers(body: fetch), freeBytes: freeBytes)
  }

  /// Where `SessionTransfers` keeps finished files and resume data for this store.
  public static func transferDirectory(in store: LocalModelStore) -> URL {
    store.root.appendingPathComponent(".transfers", isDirectory: true)
  }

  /// Downloads every missing file, then marks the model installed. All files are requested at
  /// once, so none is left to be requested after the app has gone to the background. A file that
  /// fails does not stop the others: what finishes stays on disk, and the first failure is thrown
  /// when all are done. `progress` receives the fraction of the model's total bytes that is on
  /// disk or downloaded so far, 0...1.
  public func install(
    _ model: LocalModel, progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws {
    if store.state(of: model) == .installed {
      progress(1)
      return
    }
    let missing = store.missingFiles(of: model)
    let needed = missing.reduce(Int64(0)) { $0 + $1.bytes }
    // What the transfers already hold is on this volume and counted as used.
    let inHand = await transfers.bytesInHand(among: missing.map(model.url(for:)))
    if let free = freeBytes(store.root), free < max(0, needed - inHand) + 100_000_000 {
      let megabytes = max(1, (needed + 999_999) / 1_000_000)
      throw Problem("Not enough free space to download \(model.title). It needs \(megabytes) MB.")
    }
    try store.begin(model)
    let tally = Tally(total: model.bytes, onDisk: model.bytes - needed, ProgressReporter(progress))
    let store = self.store
    let transfers = self.transfers
    var failure: Error?
    await withTaskGroup(of: Error?.self) { group in
      for file in missing {
        group.addTask {
          do {
            let temporary = try await transfers.fetch(model.url(for: file)) { received in
              tally.received(received, of: file)
            }
            try store.place(temporary, as: file, of: model)
            tally.received(file.bytes, of: file)
            return nil
          } catch {
            return error
          }
        }
      }
      for await error in group {
        // A real failure says more than the cancellation that may follow it.
        if let error, failure == nil || failure is CancellationError { failure = error }
      }
    }
    try Task.checkCancellation()
    if let failure { throw failure }
    try store.markInstalled(model)
    tally.finish()
  }

  /// Stops this model's transfers and deletes what they left outside the model's folder.
  public func discard(_ model: LocalModel) async {
    await transfers.discard(model.files.map(model.url(for:)))
  }

  /// True when a transfer for this model is running, or has finished, with nobody waiting for it.
  public func hasUnattendedTransfers(_ model: LocalModel) async -> Bool {
    let urls = store.missingFiles(of: model).map(model.url(for:))
    return await !transfers.unattended(among: urls).isEmpty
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

  /// Downloads that run while the app does, for the Mac.
  public static func downloadConfiguration() -> URLSessionConfiguration {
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

  #if os(iOS) || os(macOS)
    /// Downloads that the system keeps going while the app is suspended, for iPhone and iPad. It
    /// relaunches the app when they are done. Such a session waits for a connection instead of
    /// failing without one.
    public static func backgroundConfiguration(identifier: String) -> URLSessionConfiguration {
      let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
      configuration.sessionSendsLaunchEvents = true
      // The person asked for this download and is waiting for it.
      configuration.isDiscretionary = false
      configuration.allowsExpensiveNetworkAccess = true
      configuration.timeoutIntervalForResource = 24 * 60 * 60
      return configuration
    }
  #endif
}

/// Adds up what each file has received, for one fraction of the whole model.
private final class Tally: @unchecked Sendable {
  // `lock` guards `partial`.
  private let lock = NSLock()
  private let total: Int64
  private let onDisk: Int64
  private let reporter: ProgressReporter
  private var partial: [String: Int64] = [:]

  init(total: Int64, onDisk: Int64, _ reporter: ProgressReporter) {
    self.total = total
    self.onDisk = onDisk
    self.reporter = reporter
    report(onDisk)
  }

  func received(_ bytes: Int64, of file: LocalModel.File) {
    let sum = lock.withLock { () -> Int64 in
      partial[file.path] = min(max(bytes, partial[file.path] ?? 0), file.bytes)
      return partial.values.reduce(0, +)
    }
    report(onDisk + sum)
  }

  func finish() { reporter.report(1) }

  private func report(_ bytes: Int64) {
    reporter.report(total > 0 ? Double(bytes) / Double(total) : 1)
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
