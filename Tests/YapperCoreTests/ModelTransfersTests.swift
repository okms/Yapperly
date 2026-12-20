import Foundation
import Testing

@testable import YapperCore

private let transferABC = Data("abc".utf8)
private let transferABCSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let transferHello = Data("hello".utf8)
private let transferHelloSHA = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
private let transferSpace: Int64 = 10_000_000_000_000

private func withTransferDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-transfers-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await body(url)
}

@MainActor
private func withMainTransferDirectory(_ body: @MainActor (URL) async throws -> Void) async throws {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-transfers-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: url) }
  try await body(url)
}

private func transferModel() -> LocalModel {
  LocalModel(
    id: "fixture-model", title: "Fixture", shortTitle: "Fixture", languages: ["nb"],
    runtime: .parakeetV3, repository: "example/fixture", revision: "revision-1",
    files: [
      LocalModel.File(path: "a/one.bin", bytes: Int64(transferABC.count), sha256: transferABCSHA),
      LocalModel.File(
        path: "nested/two.bin", bytes: Int64(transferHello.count), sha256: transferHelloSHA),
    ],
    creator: "Test", license: "MIT", licenseURL: URL(string: "https://example.com/license")!,
    sourceURL: URL(string: "https://example.com/source")!, summary: "Fixture model.")
}

/// Scripted transfers: each URL either delivers a body, fails, or waits until released.
private final class FakeTransfers: ModelTransfers, @unchecked Sendable {
  enum Script { case body(Data), failure(String), gated(Data) }
  private let lock = NSLock()
  private let directory: URL
  private var scripts: [URL: Script]
  private var gates: [URL: CheckedContinuation<Void, Never>] = [:]
  private var released: Set<URL> = []
  private(set) var started: [URL] = []
  private(set) var discarded: [[URL]] = []
  var unattendedURLs: Set<URL> = []
  var bytesHeld: [URL: Int64] = [:]

  init(directory: URL, scripts: [URL: Script]) {
    self.directory = directory
    self.scripts = scripts
  }

  var startedURLs: [URL] { lock.withLock { started } }
  var discardedURLs: [[URL]] { lock.withLock { discarded } }

  func release(_ url: URL) {
    let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
      released.insert(url)
      return gates.removeValue(forKey: url)
    }
    gate?.resume()
  }

  func fetch(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL {
    let script = lock.withLock { () -> Script? in
      started.append(url)
      return scripts[url]
    }
    switch script {
    case .body(let data): return try write(data)
    case .failure(let message): throw Problem(message)
    case .gated(let data):
      await withCheckedContinuation { continuation in
        let open = lock.withLock { () -> Bool in
          if released.contains(url) { return true }
          gates[url] = continuation
          return false
        }
        if open { continuation.resume() }
      }
      try Task.checkCancellation()
      return try write(data)
    case nil: throw Problem("No script for \(url.lastPathComponent).")
    }
  }

  /// Like the real transfers, discarding also drops what finished with nobody waiting.
  func discard(_ urls: [URL]) async {
    lock.withLock {
      discarded.append(urls)
      unattendedURLs.subtract(urls)
    }
  }

  func unattended(among urls: [URL]) async -> [URL] {
    lock.withLock { urls.filter(unattendedURLs.contains) }
  }

  func bytesInHand(among urls: [URL]) async -> Int64 {
    lock.withLock { urls.reduce(0) { $0 + (bytesHeld[$1] ?? 0) } }
  }

  private func write(_ data: Data) throws -> URL {
    let url = directory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    return url
  }
}

private func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
  for _ in 0..<2000 {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return condition()
}

// Every file is requested while the app is still in front. A request made later, from the
// background, would wait for the system's convenience.
@Test(.timeLimit(.minutes(1))) func localModelDownloaderStartsEveryFileUpFront() async throws {
  try await withTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let one = model.url(for: model.files[0])
    let two = model.url(for: model.files[1])
    let transfers = FakeTransfers(
      directory: base, scripts: [one: .gated(transferABC), two: .gated(transferHello)])
    let downloader = LocalModelDownloader(
      store: store, transfers: transfers, freeBytes: { _ in transferSpace })
    let install = Task { try await downloader.install(model) }

    #expect(await eventually { Set(transfers.startedURLs) == [one, two] })
    transfers.release(two)
    transfers.release(one)
    try await install.value
    #expect(store.state(of: model) == .installed)
  }
}

// What the transfers already hold is on the device, so the space check does not ask for it again.
// Otherwise a download that finished in the background could not be installed on a device with
// less free space than twice the model.
@Test(.timeLimit(.minutes(1))) func localModelDownloaderCountsWhatTheTransfersHold() async throws {
  try await withTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let one = model.url(for: model.files[0])
    let two = model.url(for: model.files[1])
    let transfers = FakeTransfers(
      directory: base, scripts: [one: .body(transferABC), two: .body(transferHello)])
    transfers.bytesHeld = [two: Int64(transferHello.count)]
    // Enough for the 100 MB margin and the file that is not held, not for both files.
    let free = 100_000_000 + Int64(transferABC.count) + 1
    let downloader = LocalModelDownloader(
      store: store, transfers: transfers, freeBytes: { _ in free })

    try await downloader.install(model)
    #expect(store.state(of: model) == .installed)
  }
}

// One file failing does not throw away the others: they finish and stay on disk for the retry.
@Test(.timeLimit(.minutes(1))) func localModelDownloaderKeepsOtherFilesWhenOneFails() async throws {
  try await withTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let one = model.url(for: model.files[0])
    let two = model.url(for: model.files[1])
    let transfers = FakeTransfers(
      directory: base, scripts: [one: .failure("The connection was lost."), two: .gated(transferHello)])
    let downloader = LocalModelDownloader(
      store: store, transfers: transfers, freeBytes: { _ in transferSpace })
    let install = Task { try await downloader.install(model) }

    #expect(await eventually { Set(transfers.startedURLs) == [one, two] })
    transfers.release(two)
    do {
      try await install.value
      Issue.record("Expected the failed file to fail the install")
    } catch let error as Problem {
      #expect(error.errorDescription == "The connection was lost.")
    }
    #expect(store.state(of: model) == .partial(bytes: Int64(transferHello.count)))
    #expect(store.missingFiles(of: model) == [model.files[0]])
  }
}

@Test func localModelDownloaderDiscardsAModelsTransfers() async throws {
  try await withTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let transfers = FakeTransfers(directory: base, scripts: [:])
    let downloader = LocalModelDownloader(
      store: store, transfers: transfers, freeBytes: { _ in transferSpace })
    await downloader.discard(model)
    #expect(transfers.discardedURLs == [model.files.map { model.url(for: $0) }])
  }
}

// A download the person started and did not cancel leaves its folder behind, also before the
// first file has arrived. That is how a relaunched app knows the download is still wanted.
@Test(.timeLimit(.minutes(1))) func localModelStoreRemembersAStartedDownload() async throws {
  try await withTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    #expect(!store.wasStarted(model))
    let one = model.url(for: model.files[0])
    let two = model.url(for: model.files[1])
    let transfers = FakeTransfers(
      directory: base, scripts: [one: .gated(transferABC), two: .gated(transferHello)])
    let downloader = LocalModelDownloader(
      store: store, transfers: transfers, freeBytes: { _ in transferSpace })
    let install = Task { try await downloader.install(model) }
    #expect(await eventually { Set(transfers.startedURLs) == [one, two] })
    #expect(store.wasStarted(model))
    #expect(store.state(of: model) == .missing)
    install.cancel()
    transfers.release(one)
    transfers.release(two)
    _ = try? await install.value
    try store.remove(model)
    #expect(!store.wasStarted(model))
  }
}

#if canImport(Darwin)
  // A model is hundreds of megabytes that can be downloaded again, and so is a file on its way.
  @Test(.timeLimit(.minutes(1))) func startedDownloadsStayOutOfBackups() async throws {
    try await withTransferDirectory { base in
      let store = LocalModelStore(root: base.appendingPathComponent("models"))
      let model = transferModel()
      try store.begin(model)
      let folder = store.root.appendingPathComponent(model.id)
      #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

      let directory = base.appendingPathComponent("transfers")
      let transfers = stubbedTransfers(in: directory)
      defer { transfers.close() }
      let file = try await transfers.fetch(URL(string: "https://example.com/ok/model.bin")!) { _ in }
      try? FileManager.default.removeItem(at: file)
      #expect(
        try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
  }
#endif

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryRemoveDiscardsTransfers() async throws {
  try await withMainTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let urls = model.files.map { model.url(for: $0) }
    let transfers = FakeTransfers(
      directory: base, scripts: [urls[0]: .gated(transferABC), urls[1]: .gated(transferHello)])
    let library = LocalModelLibrary(
      store: store,
      downloader: LocalModelDownloader(
        store: store, transfers: transfers, freeBytes: { _ in transferSpace }),
      models: [model])

    library.download(model)
    #expect(await eventually { Set(transfers.startedURLs) == Set(urls) })
    library.cancel(model)
    transfers.release(urls[0])
    transfers.release(urls[1])
    await library.settle()
    #expect(library.status(of: model) == .missing)
    #expect(transfers.discardedURLs == [urls])
    #expect(!store.wasStarted(model))

    // Removing with nothing running clears leftovers too.
    library.remove(model)
    await library.settle()
    #expect(transfers.discardedURLs == [urls, urls])
  }
}

// Cancel on the download of the files a newer catalog added keeps the model, and stops its
// transfers too: a file that finished as Cancel landed must not restart the download later.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelKeepingAModelStopsItsTransfers() async throws {
  try await withMainTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let current = transferModel()
    let earlier = LocalModel(
      id: current.id, title: current.title, shortTitle: current.shortTitle,
      languages: current.languages, runtime: current.runtime, repository: current.repository,
      revision: current.revision, files: [current.files[0]], creator: current.creator,
      license: current.license, licenseURL: current.licenseURL, sourceURL: current.sourceURL,
      summary: current.summary)
    let first = base.appendingPathComponent(UUID().uuidString)
    try transferABC.write(to: first)
    try store.place(first, as: earlier.files[0], of: earlier)
    try store.markInstalled(earlier)

    let urls = current.files.map { current.url(for: $0) }
    let transfers = FakeTransfers(directory: base, scripts: [urls[1]: .gated(transferHello)])
    let library = LocalModelLibrary(
      store: store,
      downloader: LocalModelDownloader(
        store: store, transfers: transfers, freeBytes: { _ in transferSpace }),
      models: [current])

    library.download(current)
    #expect(await eventually { transfers.startedURLs == [urls[1]] })
    // The file finishes in the system's hands just as Cancel lands.
    transfers.unattendedURLs = [urls[1]]
    library.cancel(current)
    transfers.release(urls[1])
    await library.settle()

    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
    #expect(transfers.discardedURLs == [urls])
    #expect(store.wasInstalled(current))

    await library.adoptTransfers()
    await library.settle()
    #expect(transfers.startedURLs == [urls[1]])
    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
  }
}

// After a relaunch, or a return from the background, a download that kept going is picked up
// without the person asking again.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryAdoptsTransfersThatKeptGoing() async throws {
  try await withMainTransferDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = transferModel()
    let urls = model.files.map { model.url(for: $0) }
    let transfers = FakeTransfers(
      directory: base, scripts: [urls[0]: .body(transferABC), urls[1]: .body(transferHello)])
    let library = LocalModelLibrary(
      store: store,
      downloader: LocalModelDownloader(
        store: store, transfers: transfers, freeBytes: { _ in transferSpace }),
      models: [model])

    // Nothing was started: nothing is adopted, and leftovers of a cancelled download are cleared.
    transfers.unattendedURLs = [urls[1]]
    await library.adoptTransfers()
    await library.settle()
    #expect(library.status(of: model) == .missing)
    #expect(transfers.startedURLs.isEmpty)
    #expect(transfers.discardedURLs == [urls])

    // Started, and a transfer is running or has finished unattended.
    try store.begin(model)
    transfers.unattendedURLs = [urls[1]]
    await library.adoptTransfers()
    await library.settle()
    #expect(library.status(of: model) == .installed)

    // Started, but nothing kept going: the row keeps saying what happened.
    try store.remove(model)
    try store.begin(model)
    transfers.unattendedURLs = []
    library.refresh()
    await library.adoptTransfers()
    await library.settle()
    #expect(library.status(of: model) == .missing)
  }
}

/// Serves a small 200 body for paths ending in `model.bin` and 404 otherwise.
private final class StubURLProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let found = url.path.hasSuffix("model.bin")
    let status = found ? 200 : 404
    let body = found ? Data("downloaded body".utf8) : Data("not found".utf8)
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Length": "\(body.count)"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private func stubbedTransfers(in directory: URL) -> SessionTransfers {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [StubURLProtocol.self]
  return SessionTransfers(configuration: configuration, directory: directory)
}

@Test(.timeLimit(.minutes(1))) func sessionTransfersFetchAFile() async throws {
  try await withTransferDirectory { base in
    let transfers = stubbedTransfers(in: base.appendingPathComponent("transfers"))
    defer { transfers.close() }
    let url = URL(string: "https://example.com/ok/model.bin")!
    let file = try await transfers.fetch(url) { _ in }
    #expect(try Data(contentsOf: file) == Data("downloaded body".utf8))
    #expect(await transfers.unattended(among: [url]).isEmpty)
  }
}

@Test(.timeLimit(.minutes(1))) func sessionTransfersReportAnHTTPError() async throws {
  try await withTransferDirectory { base in
    let transfers = stubbedTransfers(in: base.appendingPathComponent("transfers"))
    defer { transfers.close() }
    let url = URL(string: "https://example.com/missing/other.bin")!
    do {
      _ = try await transfers.fetch(url) { _ in }
      Issue.record("Expected a non-2xx status to throw a Problem")
    } catch let error as Problem {
      #expect(error.errorDescription == "The model server answered with status 404.")
    }
    #expect(await transfers.unattended(among: [url]).isEmpty)
  }
}

// A file that finished while nobody was waiting, for example after the system relaunched the
// app, is kept and handed to the next request for the same URL without a new download.
@Test(.timeLimit(.minutes(1))) func sessionTransfersHandOverAFileThatFinishedUnattended() async throws {
  try await withTransferDirectory { base in
    let directory = base.appendingPathComponent("transfers")
    let transfers = stubbedTransfers(in: directory)
    defer { transfers.close() }
    // The stub answers 404 for this URL, so a body can only come from the held file.
    let url = URL(string: "https://example.com/missing/held.bin")!
    let other = URL(string: "https://example.com/missing/other.bin")!
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("held body".utf8).write(to: transfers.heldFile(for: url))

    #expect(await transfers.unattended(among: [url, other]) == [url])
    #expect(await transfers.bytesInHand(among: [url, other]) == Int64("held body".utf8.count))
    let file = try await transfers.fetch(url) { _ in }
    #expect(try Data(contentsOf: file) == Data("held body".utf8))
    #expect(await transfers.unattended(among: [url, other]).isEmpty)
  }
}

@Test(.timeLimit(.minutes(1))) func sessionTransfersDiscardWhatWasLeft() async throws {
  try await withTransferDirectory { base in
    let directory = base.appendingPathComponent("transfers")
    let transfers = stubbedTransfers(in: directory)
    defer { transfers.close() }
    let url = URL(string: "https://example.com/missing/held.bin")!
    let kept = URL(string: "https://example.com/missing/kept.bin")!
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for item in [url, kept] {
      try Data("held".utf8).write(to: transfers.heldFile(for: item))
      try Data("resume".utf8).write(to: transfers.resumeFile(for: item))
    }

    await transfers.discard([url])
    #expect(!FileManager.default.fileExists(atPath: transfers.heldFile(for: url).path))
    #expect(!FileManager.default.fileExists(atPath: transfers.resumeFile(for: url).path))
    #expect(FileManager.default.fileExists(atPath: transfers.heldFile(for: kept).path))
    #expect(FileManager.default.fileExists(atPath: transfers.resumeFile(for: kept).path))
  }
}

#if os(iOS) || os(macOS)
  /// On iPhone and iPad the system keeps a download going while the app is suspended and
  /// relaunches the app when it is done.
  @Test func backgroundDownloadConfiguration() {
    let configuration = LocalModelDownloader.backgroundConfiguration(identifier: "test.models")
    #expect(configuration.identifier == "test.models")
    #expect(configuration.sessionSendsLaunchEvents)
    #expect(!configuration.isDiscretionary)
    #expect(configuration.allowsExpensiveNetworkAccess)
  }
#endif
