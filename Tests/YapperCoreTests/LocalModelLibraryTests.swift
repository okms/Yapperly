import Foundation
import Testing

@testable import YapperCore

private let libraryABCData = Data("abc".utf8)
private let libraryABCHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let libraryHelloData = Data("hello".utf8)
private let libraryHelloHash = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
private let libraryEnoughSpace: Int64 = 10_000_000_000_000

@MainActor
private func withLibraryTempDirectory(
  _ body: @MainActor (URL) async throws -> Void
) async throws {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-library-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: url) }
  try await body(url)
}

private func writeLibraryTemp(_ data: Data, in directory: URL) throws -> URL {
  let url = directory.appendingPathComponent(UUID().uuidString)
  try data.write(to: url)
  return url
}

private func libraryFixtureModel(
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
        LocalModel.File(
          path: "a/one.bin", bytes: Int64(libraryABCData.count), sha256: libraryABCHash),
        LocalModel.File(
          path: "nested/deep/two.bin", bytes: Int64(libraryHelloData.count),
          sha256: libraryHelloHash),
      ],
    creator: "Test",
    license: "MIT",
    licenseURL: URL(string: "https://example.com/license")!,
    sourceURL: URL(string: "https://example.com/source")!,
    summary: "Fixture model."
  )
}

private func libraryDownloader(
  store: LocalModelStore,
  fetch: @escaping LocalModelDownloader.Fetch
) -> LocalModelDownloader {
  LocalModelDownloader(store: store, fetch: fetch, freeBytes: { _ in libraryEnoughSpace })
}

/// Guards a value behind a lock so sendable fetch closures can record test observations.
private final class LibraryLocked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) { storage = value }

  func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(&storage)
  }
}

private actor LibraryStartSignal {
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

@MainActor
private final class LibraryStatusRecorder {
  var statuses: [LocalModelStatus] = []
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryReportsDiskState() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      throw Problem("Unexpected fetch.")
    }
    let downloader = libraryDownloader(store: store, fetch: fetch)

    let fresh = LocalModelLibrary(store: store, downloader: downloader, models: [model])
    #expect(fresh.status(of: model) == .missing)

    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    try store.place(
      try writeLibraryTemp(libraryHelloData, in: downloads), as: model.files[1], of: model)
    try store.markInstalled(model)
    let installed = LocalModelLibrary(store: store, downloader: downloader, models: [model])
    #expect(installed.status(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryDownloadsAndInstallsModel() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): libraryABCData,
      model.url(for: model.files[1]): libraryHelloData,
    ]
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      try writeLibraryTemp(contents[url]!, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])
    let recorder = LibraryStatusRecorder()
    library.onChange = { recorder.statuses.append(library.status(of: model)) }

    library.download(model)
    #expect(library.status(of: model) == .downloading(fraction: 0))
    await library.settle()

    #expect(library.status(of: model) == .installed)
    #expect(store.state(of: model) == .installed)
    for file in model.files {
      let destination = store.directory(for: model).appendingPathComponent(file.path)
      #expect(try Data(contentsOf: destination) == contents[model.url(for: file)]!)
    }
    #expect(!recorder.statuses.isEmpty)
    #expect(recorder.statuses.contains(.installed))
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryReportsMonotonicProgress() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let first = LocalModel.File(
      path: "first.bin", bytes: 4,
      sha256: "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589")
    let second = LocalModel.File(
      path: "second.bin", bytes: 6,
      sha256: "d75c81a21769f7d887863c2a0a84170a10917f6ce61bdc98025a5821a135a63a")
    let model = libraryFixtureModel(files: [first, second])
    let firstURL = model.url(for: first)
    let secondURL = model.url(for: second)
    // Both files are requested at once. The second waits for the first's reports, so the
    // fractions below are exact.
    let firstReported = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { url, received in
      if url == firstURL {
        received(1)
        received(3)
        await firstReported.signal()
        return try writeLibraryTemp(Data("abcd".utf8), in: downloads)
      }
      #expect(url == secondURL)
      await firstReported.wait()
      received(3)
      received(6)
      return try writeLibraryTemp(Data("efghij".utf8), in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])
    let recorder = LibraryStatusRecorder()
    library.onChange = { recorder.statuses.append(library.status(of: model)) }

    library.download(model)
    await library.settle()

    let fractions: [Double] = recorder.statuses.compactMap { status in
      if case .downloading(let fraction) = status { return fraction }
      return nil
    }
    #expect(fractions.count >= 3)
    #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })
    #expect(fractions.contains { abs($0 - 0.3) < 0.0001 })
    #expect(abs((fractions.last ?? -1) - 1) < 0.0001)
    #expect(library.status(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryRetriesAfterFailure() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): libraryABCData,
      model.url(for: model.files[1]): libraryHelloData,
    ]
    let attempts = LibraryLocked(0)
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      let attempt = attempts.withLock { value -> Int in
        value += 1
        return value
      }
      if attempt == 1 {
        throw Problem("Fixture fetch failed.")
      }
      return try writeLibraryTemp(contents[url]!, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await library.settle()
    #expect(library.status(of: model) == .failed("Fixture fetch failed."))

    library.download(model)
    await library.settle()
    #expect(library.status(of: model) == .installed)
    #expect(store.state(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelStaysMissing() async throws {
  try await withLibraryTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let started = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      await started.signal()
      try await Task.sleep(for: .seconds(60))
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    #expect(library.status(of: model) == .downloading(fraction: 0))
    await started.wait()
    library.cancel(model)
    #expect(library.status(of: model) == .missing)
    await library.settle()
    #expect(library.status(of: model) == .missing)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelThenDownloadAgainInstalls() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): libraryABCData,
      model.url(for: model.files[1]): libraryHelloData,
    ]
    let started = LibraryStartSignal()
    let attempts = LibraryLocked(0)
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      let attempt = attempts.withLock { value -> Int in
        value += 1
        return value
      }
      if attempt == 1 {
        await started.signal()
        try await Task.sleep(for: .seconds(60))
        throw Problem("Unexpected fetch.")
      }
      return try writeLibraryTemp(contents[url]!, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await started.wait()
    library.cancel(model)
    #expect(library.status(of: model) == .missing)
    library.download(model)
    #expect(library.status(of: model) == .downloading(fraction: 0))
    await library.settle()

    #expect(library.status(of: model) == .installed)
    #expect(store.state(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryRemoveInstalledModel() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    try store.place(
      try writeLibraryTemp(libraryHelloData, in: downloads), as: model.files[1], of: model)
    try store.markInstalled(model)
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])
    #expect(library.status(of: model) == .installed)

    library.remove(model)
    #expect(library.status(of: model) == .missing)
    #expect(store.state(of: model) == .missing)
    #expect(
      !FileManager.default.fileExists(
        atPath: store.root.appendingPathComponent(model.id).path))
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryRemoveDuringDownloadDeletesFiles() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let firstURL = model.url(for: model.files[0])
    let secondStarted = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      if url == firstURL {
        return try writeLibraryTemp(libraryABCData, in: downloads)
      }
      await secondStarted.signal()
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(5))
      }
      return try writeLibraryTemp(libraryHelloData, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await secondStarted.wait()
    library.remove(model)
    #expect(library.status(of: model) == .missing)
    await library.settle()

    #expect(library.status(of: model) == .missing)
    #expect(store.state(of: model) == .missing)
    #expect(
      !FileManager.default.fileExists(
        atPath: store.root.appendingPathComponent(model.id).path))
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryDownloadInstalledModelSkipsFetch() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    try store.place(
      try writeLibraryTemp(libraryHelloData, in: downloads), as: model.files[1], of: model)
    try store.markInstalled(model)
    let attempts = LibraryLocked(0)
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      attempts.withLock { $0 += 1 }
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await library.settle()

    #expect(attempts.withLock { $0 } == 0)
    #expect(library.status(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryRefreshPicksUpInstalledModel() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])
    #expect(library.status(of: model) == .missing)

    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    try store.place(
      try writeLibraryTemp(libraryHelloData, in: downloads), as: model.files[1], of: model)
    try store.markInstalled(model)
    library.refresh()

    #expect(library.status(of: model) == .installed)
  }
}

/// Remove, then download again before the removed download has stopped. The pending removal must
/// not delete what the new download installs.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryDownloadAfterRemoveKeepsNewFiles() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let contents: [URL: Data] = [
      model.url(for: model.files[0]): libraryABCData,
      model.url(for: model.files[1]): libraryHelloData,
    ]
    let calls = LibraryLocked(0)
    let firstStarted = LibraryStartSignal()
    let release = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      // Only the very first request, from the download that is removed, hangs until released.
      if calls.withLock({ $0 += 1; return $0 }) == 1 {
        await firstStarted.signal()
        await release.wait()
      }
      return try writeLibraryTemp(contents[url]!, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await firstStarted.wait()
    library.remove(model)
    library.download(model)
    // Give a download that does not wait for the removal time to install its files.
    try await Task.sleep(for: .milliseconds(300))
    await release.signal()
    await library.settle()

    #expect(library.status(of: model) == .installed)
    #expect(store.state(of: model) == .installed)
  }
}

/// Cancel is a decision to stop, so it leaves nothing behind on disk.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelDeletesWhatWasDownloaded() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    let firstURL = model.url(for: model.files[0])
    let secondStarted = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      if url == firstURL { return try writeLibraryTemp(libraryABCData, in: downloads) }
      await secondStarted.signal()
      try await Task.sleep(for: .seconds(60))
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    library.download(model)
    await secondStarted.wait()
    // Both files are requested at once, so the first may still be on its way into place.
    let firstPlaced = LocalModelStore.State.partial(bytes: Int64(libraryABCData.count))
    for _ in 0..<2000 where store.state(of: model) != firstPlaced {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(store.state(of: model) == firstPlaced)
    library.cancel(model)
    await library.settle()

    #expect(library.status(of: model) == .missing)
    #expect(store.state(of: model) == .missing)
  }
}

/// Files left by a download that failed, or that the app did not live to finish, are reported, so
/// the screens can offer to continue or to delete them.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryReportsAnUnfinishedDownload() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = libraryFixtureModel()
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      try writeLibraryTemp(libraryHelloData, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [model])

    #expect(library.status(of: model) == .failed("The download did not finish."))
    library.remove(model)
    await library.settle()
    #expect(library.status(of: model) == .missing)
    #expect(store.state(of: model) == .missing)

    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: model.files[0], of: model)
    library.refresh()
    #expect(library.status(of: model) == .failed("The download did not finish."))
    library.download(model)
    await library.settle()
    #expect(library.status(of: model) == .installed)
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryAsksForTheRestWhenAnInstalledModelGainsFiles() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let current = libraryFixtureModel()
    let earlier = libraryFixtureModel(files: [current.files[0]])
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: earlier.files[0], of: earlier)
    try store.markInstalled(earlier)
    #expect(store.state(of: earlier) == .installed)

    final class Fetched: @unchecked Sendable {
      private let lock = NSLock()
      private var paths: [String] = []
      func add(_ path: String) { lock.withLock { paths.append(path) } }
      var all: [String] { lock.withLock { paths } }
    }
    let fetched = Fetched()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      fetched.add(url.lastPathComponent)
      return try writeLibraryTemp(libraryHelloData, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [current])

    // The same model and revision, now with one more file than the installed copy has.
    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
    library.download(current)
    await library.settle()
    #expect(library.status(of: current) == .installed)
    #expect(fetched.all == ["two.bin"])
  }
}

/// Cancelling the download of files a newer catalog added stops only that download. The model was
/// complete before, so its files stay, and the row asks for the rest again.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelKeepsAModelThatWasComplete() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let current = libraryFixtureModel()
    let earlier = libraryFixtureModel(files: [current.files[0]])
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: earlier.files[0], of: earlier)
    try store.markInstalled(earlier)

    let started = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      await started.signal()
      try await Task.sleep(for: .seconds(60))
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [current])

    library.download(current)
    await started.wait()
    library.cancel(current)
    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
    await library.settle()

    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
    #expect(store.state(of: current) == .partial(bytes: Int64(libraryABCData.count)))
    #expect(store.wasInstalled(current))
  }
}

/// A download started right after such a Cancel waits for the stopped one and then fetches only
/// what is missing.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryDownloadAfterCancellingTheRestInstalls() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let current = libraryFixtureModel()
    let earlier = libraryFixtureModel(files: [current.files[0]])
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: earlier.files[0], of: earlier)
    try store.markInstalled(earlier)

    let calls = LibraryLocked(0)
    let started = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { url, _ in
      let call = calls.withLock { count -> Int in
        count += 1
        return count
      }
      if call == 1 {
        await started.signal()
        try await Task.sleep(for: .seconds(60))
        throw Problem("Unexpected fetch.")
      }
      #expect(url.lastPathComponent == "two.bin")
      return try writeLibraryTemp(libraryHelloData, in: downloads)
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [current])

    library.download(current)
    await started.wait()
    library.cancel(current)
    library.download(current)
    // A second Cancel while the first stopped download unwinds still keeps the model.
    library.cancel(current)
    #expect(
      library.status(of: current)
        == .failed("Part of this model is missing. Try again to download the rest."))
    library.download(current)
    await library.settle()

    #expect(library.status(of: current) == .installed)
    #expect(store.state(of: current) == .installed)
    #expect(calls.withLock { $0 } == 2)
  }
}

/// Cancel after Remove and a new download deletes the model, as Remove asked, instead of asking for
/// the rest of a model that is about to be gone.
@MainActor @Test(.timeLimit(.minutes(1))) func localModelLibraryCancelAfterRemoveDoesNotKeepTheModel() async throws {
  try await withLibraryTempDirectory { base in
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let current = libraryFixtureModel()
    let earlier = libraryFixtureModel(files: [current.files[0]])
    try store.place(
      try writeLibraryTemp(libraryABCData, in: downloads), as: earlier.files[0], of: earlier)
    try store.markInstalled(earlier)

    let started = LibraryStartSignal()
    let fetch: LocalModelDownloader.Fetch = { _, _ in
      await started.signal()
      try await Task.sleep(for: .seconds(60))
      throw Problem("Unexpected fetch.")
    }
    let library = LocalModelLibrary(
      store: store, downloader: libraryDownloader(store: store, fetch: fetch), models: [current])

    library.download(current)
    await started.wait()
    library.remove(current)
    library.download(current)
    library.cancel(current)
    await library.settle()

    #expect(library.status(of: current) == .missing)
    #expect(store.state(of: current) == .missing)
  }
}
