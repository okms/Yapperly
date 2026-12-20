import Foundation
import Testing

@testable import YapperCore

private let downloadABC = Data("abc".utf8)
private let downloadABCSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let downloadHello = Data("hello".utf8)
private let downloadHelloSHA = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
private let hugeSpace: Int64 = 10_000_000_000_000

private enum StubFailure: Error, Equatable {
  case fetchFailed
}

private func withDownloaderTempDirectory(_ body: (URL) async throws -> Void) async throws {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-downloader-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: url) }
  try await body(url)
}

private func writeDownloadTemp(_ data: Data, in directory: URL) throws -> URL {
  let url = directory.appendingPathComponent(UUID().uuidString)
  try data.write(to: url)
  return url
}

private func downloaderModel(
  id: String = "fixture-model",
  title: String = "Fixture",
  revision: String = "revision-1",
  files: [LocalModel.File]? = nil
) -> LocalModel {
  LocalModel(
    id: id,
    title: title,
    shortTitle: title,
    languages: ["nb"],
    runtime: .parakeetV3,
    repository: "example/fixture",
    revision: revision,
    files: files
      ?? [
        LocalModel.File(path: "a/one.bin", bytes: Int64(downloadABC.count), sha256: downloadABCSHA),
        LocalModel.File(
          path: "nested/deep/two.bin", bytes: Int64(downloadHello.count),
          sha256: downloadHelloSHA),
      ],
    creator: "Test",
    license: "MIT",
    licenseURL: URL(string: "https://example.com/license")!,
    sourceURL: URL(string: "https://example.com/source")!,
    summary: "Fixture model."
  )
}

/// Guards a value behind a lock so sendable closures can record test observations.
private final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) { storage = value }

  func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(&storage)
  }
}

private actor FetchLog {
  private var urls: [URL] = []
  func append(_ url: URL) { urls.append(url) }
  func values() -> [URL] { urls }
}

private actor StartSignal {
  private var started = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func signal() {
    started = true
    for waiter in waiters { waiter.resume() }
    waiters.removeAll()
  }

  func wait() async {
    if started { return }
    await withCheckedContinuation { waiters.append($0) }
  }
}

@Test func localModelDownloaderInstallsFilesInOrder() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let model = downloaderModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): downloadABC,
      model.url(for: model.files[1]): downloadHello,
    ]
    let log = FetchLog()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      await log.append(url)
      let file = try writeDownloadTemp(contents[url]!, in: downloads)
      return file
    }
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    try await downloader.install(model)

    #expect(await log.values() == model.files.map { model.url(for: $0) })
    #expect(store.state(of: model) == .installed)
    for file in model.files {
      let destination = store.directory(for: model).appendingPathComponent(file.path)
      #expect(try Data(contentsOf: destination) == contents[model.url(for: file)]!)
    }
  }
}

@Test func localModelDownloaderSkipsInstalledModel() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let model = downloaderModel()
    try store.place(
      try writeDownloadTemp(downloadABC, in: downloads), as: model.files[0], of: model)
    try store.place(
      try writeDownloadTemp(downloadHello, in: downloads), as: model.files[1], of: model)
    try store.markInstalled(model)

    let log = FetchLog()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      await log.append(url)
      throw StubFailure.fetchFailed
    }
    let progressLog = Locked<[Double]>([])
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    try await downloader.install(model) { value in
      progressLog.withLock { $0.append(value) }
    }

    #expect(await log.values().isEmpty)
    #expect(progressLog.withLock { $0 } == [1])
  }
}

@Test func localModelDownloaderResumesMissingFiles() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let model = downloaderModel()
    try store.place(
      try writeDownloadTemp(downloadABC, in: downloads), as: model.files[0], of: model)

    let log = FetchLog()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      await log.append(url)
      return try writeDownloadTemp(downloadHello, in: downloads)
    }
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    try await downloader.install(model)

    #expect(await log.values() == [model.url(for: model.files[1])])
    #expect(store.state(of: model) == .installed)
    let destination = store.directory(for: model).appendingPathComponent(model.files[1].path)
    #expect(try Data(contentsOf: destination) == downloadHello)
  }
}

@Test func localModelDownloaderReportsMonotonicProgress() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let first = LocalModel.File(
      path: "a/first.bin", bytes: 4,
      sha256: "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589")
    let second = LocalModel.File(
      path: "b/second.bin", bytes: 6,
      sha256: "d75c81a21769f7d887863c2a0a84170a10917f6ce61bdc98025a5821a135a63a")
    let model = downloaderModel(files: [first, second])
    try store.place(
      try writeDownloadTemp(Data("abcd".utf8), in: downloads), as: first, of: model)

    let fetch: LocalModelDownloader.Fetch = { _, received in
      received(3)
      received(6)
      return try writeDownloadTemp(Data("efghij".utf8), in: downloads)
    }
    let progressLog = Locked<[Double]>([])
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    try await downloader.install(model) { value in
      progressLog.withLock { $0.append(value) }
    }

    let fractions = progressLog.withLock { $0 }
    #expect(fractions.count >= 3)
    #expect(abs((fractions.first ?? -1) - 0.4) < 0.0001)
    #expect(abs((fractions.last ?? -1) - 1) < 0.0001)
    #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })
    #expect(fractions.contains { abs($0 - 0.7) < 0.0001 })
    #expect(store.state(of: model) == .installed)
  }
}

@Test func localModelDownloaderRejectsWrongHash() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let model = downloaderModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): downloadABC,
      model.url(for: model.files[1]): Data("xxxxx".utf8),
    ]
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      try writeDownloadTemp(contents[url]!, in: downloads)
    }
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    do {
      try await downloader.install(model)
      Issue.record("Expected install to fail on a wrong hash")
    } catch let error as Problem {
      #expect(error.errorDescription?.contains("did not match the published model") == true)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    #expect(store.state(of: model) != .installed)
    let first = store.directory(for: model).appendingPathComponent(model.files[0].path)
    #expect(try Data(contentsOf: first) == downloadABC)
    let second = store.directory(for: model).appendingPathComponent(model.files[1].path)
    #expect(!FileManager.default.fileExists(atPath: second.path))
  }
}

@Test func localModelDownloaderPropagatesFetchError() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = downloaderModel()
    let fetch: LocalModelDownloader.Fetch = { _, _ in throw StubFailure.fetchFailed }
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    do {
      try await downloader.install(model)
      Issue.record("Expected install to fail when fetch throws")
    } catch let error as StubFailure {
      #expect(error == .fetchFailed)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    #expect(store.state(of: model) != .installed)
  }
}

@Test func localModelDownloaderChecksFreeSpace() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let model = downloaderModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): downloadABC,
      model.url(for: model.files[1]): downloadHello,
    ]

    let log = FetchLog()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      await log.append(url)
      return try writeDownloadTemp(contents[url]!, in: downloads)
    }
    let tight = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in 0 })
    do {
      try await tight.install(model)
      Issue.record("Expected install to fail with too little free space")
    } catch let error as Problem {
      #expect(error.errorDescription == "Not enough free space to download Fixture. It needs 1 MB.")
      #expect(error.errorDescription?.contains(model.title) == true)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    #expect(await log.values().isEmpty)
    #expect(store.state(of: model) != .installed)

    let unknown = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in nil })
    try await unknown.install(model)
    #expect(await log.values().count == 2)
    #expect(store.state(of: model) == .installed)
  }
}

@Test func localModelDownloaderCancellationLeavesModelUninstalled() async throws {
  try await withDownloaderTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = downloaderModel()
    let started = StartSignal()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      await started.signal()
      try await Task.sleep(for: .seconds(60))
      throw StubFailure.fetchFailed
    }
    let downloader = LocalModelDownloader(
      store: store, fetch: fetch, freeBytes: { _ in hugeSpace })
    let task = Task { try await downloader.install(model) }
    await started.wait()
    task.cancel()
    do {
      try await task.value
      Issue.record("Expected install to be cancelled")
    } catch is CancellationError {
    } catch {
      Issue.record("Expected CancellationError, got \(error)")
    }
    #expect(store.state(of: model) != .installed)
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

@Test func localModelDownloaderDefaultDownloadFetchesFile() async throws {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [StubURLProtocol.self]
  let url = URL(string: "https://example.com/ok/model.bin")!
  let file = try await LocalModelDownloader.downloadTask(
    for: url, received: { _ in }, configuration: configuration)
  defer { try? FileManager.default.removeItem(at: file) }
  #expect(try Data(contentsOf: file) == Data("downloaded body".utf8))
}

@Test func localModelDownloaderDefaultDownloadReportsHTTPError() async throws {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [StubURLProtocol.self]
  let url = URL(string: "https://example.com/missing/other.bin")!
  do {
    let file = try await LocalModelDownloader.downloadTask(
      for: url, received: { _ in }, configuration: configuration)
    try? FileManager.default.removeItem(at: file)
    Issue.record("Expected a non-2xx status to throw a Problem")
  } catch let error as Problem {
    #expect(error.errorDescription == "The model server answered with status 404.")
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

#if canImport(Darwin)
  /// Offline, a download must fail with the system's message instead of sitting at 0 %.
  @Test func localModelDownloadDoesNotWaitForAConnection() {
    let configuration = LocalModelDownloader.downloadConfiguration()
    #expect(configuration.waitsForConnectivity == false)
    #expect(configuration.allowsExpensiveNetworkAccess)
  }
#endif
