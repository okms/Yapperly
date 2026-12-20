import Foundation
import Testing
import YapperCore

private let abc = Data("abc".utf8)
private let abcSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let hello = Data("hello".utf8)
private let helloSHA = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"

private func withTempDirectory(_ body: (URL) throws -> Void) throws {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-local-models-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: url) }
  try body(url)
}

private func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
  let url = directory.appendingPathComponent(name)
  try data.write(to: url)
  return url
}

private func testModel(
  id: String = "fixture-model",
  revision: String = "revision-1",
  files: [LocalModel.File]? = nil
) -> LocalModel {
  LocalModel(
    id: id,
    title: "Fixture",
    shortTitle: "Fixture",
    languages: ["nb"],
    runtime: .parakeetV3,
    repository: "example/fixture",
    revision: revision,
    files: files
      ?? [
        LocalModel.File(path: "a/one.bin", bytes: Int64(abc.count), sha256: abcSHA),
        LocalModel.File(
          path: "nested/deep/two.bin", bytes: Int64(hello.count), sha256: helloSHA),
      ],
    creator: "Test",
    license: "MIT",
    licenseURL: URL(string: "https://example.com/license")!,
    sourceURL: URL(string: "https://example.com/source")!,
    summary: "Fixture model."
  )
}

private func problemMessage(_ body: () throws -> Void) -> String? {
  do {
    try body()
  } catch let error as Problem {
    return error.errorDescription
  } catch {
    return nil
  }
  return nil
}

@Test func localModelCatalog() {
  let models = LocalModels.all
  #expect(models.count == 4)
  #expect(Set(models.map(\.id)).count == models.count)
  #expect(models.allSatisfy { $0.id != LocalModels.appleSpeech })

  let norwegian = LocalModels.model("klang-pianissimo-no")
  #expect(norwegian?.files.count == 21)
  #expect(norwegian?.bytes == 648_782_144)
  #expect(norwegian?.files.reduce(0) { $0 + $1.bytes } == 648_782_144)

  let danish = LocalModels.model("klang-pianissimo-da")
  #expect(danish?.files.count == 18)
  #expect(danish?.bytes == 631_355_155)
  #expect(danish?.files.reduce(0) { $0 + $1.bytes } == 631_355_155)

  let swedish = LocalModels.model("klang-pianissimo-sv")
  #expect(swedish?.files.count == 21)
  #expect(swedish?.bytes == 631_365_103)
  #expect(swedish?.languages == ["sv"])
  #expect(swedish?.repository == "magnushjelm/pianissimo-sv-coreml")

  let parakeet = LocalModels.model("parakeet-tdt-v3")
  #expect(parakeet?.files.count == 21)
  #expect(parakeet?.bytes == 483_105_645)
  #expect(parakeet?.files.reduce(0) { $0 + $1.bytes } == 483_105_645)

  let lowerHex = Set("0123456789abcdef")
  for model in models {
    #expect(model.revision.count == 40)
    #expect(model.revision.allSatisfy { $0.isHexDigit })
    for file in model.files {
      #expect(!file.path.hasPrefix("/"))
      #expect(!file.path.split(separator: "/").contains(".."))
      #expect(file.sha256.count == 64)
      #expect(file.sha256.allSatisfy { lowerHex.contains($0) })
    }
  }
}

@Test func localModelURL() throws {
  let norwegian = try #require(LocalModels.model("klang-pianissimo-no"))
  let encoder = try #require(
    norwegian.files.first {
      $0.path == "Encoder.mlmodelc/weights/weight.bin"
    })
  #expect(
    norwegian.url(for: encoder).absoluteString
      == "https://huggingface.co/KlangAI/pianissimo-no-coreml/resolve/d93fe7c49d87ab03355507324a58118990a025a3/Encoder.mlmodelc/weights/weight.bin"
  )
}

@Test func localModelLanguageSupport() throws {
  let norwegian = try #require(LocalModels.model("klang-pianissimo-no"))
  for tag in ["nb-NO", "nb_NO", "NB", "no", "nn-NO", "nn"] {
    #expect(norwegian.supports(language: tag))
  }
  for tag in ["sv-SE", ""] {
    #expect(!norwegian.supports(language: tag))
  }
}

@Test func localModelLanguageMatching() {
  #expect(
    LocalModels.matching(languages: ["nb-NO", "en-US"]).map(\.id)
      == ["klang-pianissimo-no", "parakeet-tdt-v3"])
  #expect(
    LocalModels.matching(languages: ["da-DK"]).map(\.id)
      == ["klang-pianissimo-da", "parakeet-tdt-v3"])
  #expect(
    LocalModels.matching(languages: []).map(\.id)
      == ["klang-pianissimo-no", "klang-pianissimo-da", "klang-pianissimo-sv", "parakeet-tdt-v3"])
  #expect(LocalModels.matching(languages: ["nn-NO"]).map(\.id) == ["klang-pianissimo-no"])
  #expect(LocalModels.matching(languages: ["fi-FI"]).map(\.id) == ["parakeet-tdt-v3"])
  #expect(LocalModels.matching(languages: ["ja-JP"]).isEmpty)
}

@Test func localModelStoreLifecycle() throws {
  try withTempDirectory { base in
    let root = base.appendingPathComponent("models", isDirectory: true)
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let store = LocalModelStore(root: root)
    let model = testModel()

    #expect(store.state(of: model) == .missing)
    #expect(store.missingFiles(of: model).count == 2)

    let first = try write(abc, named: "one", in: downloads)
    try store.place(first, as: model.files[0], of: model)
    #expect(store.state(of: model) == .partial(bytes: Int64(abc.count)))
    #expect(store.missingFiles(of: model) == [model.files[1]])
    let incompleteMessage = problemMessage { try store.markInstalled(model) }
    #expect(incompleteMessage == "The model download is incomplete.")

    let second = try write(hello, named: "two", in: downloads)
    try store.place(second, as: model.files[1], of: model)
    #expect(store.state(of: model) == .partial(bytes: Int64(abc.count + hello.count)))
    #expect(store.missingFiles(of: model).isEmpty)

    try store.markInstalled(model)
    #expect(store.state(of: model) == .installed)

    let destination = store.directory(for: model).appendingPathComponent(model.files[0].path)
    try Data("x".utf8).write(to: destination)
    #expect(store.state(of: model) != .installed)
    #expect(store.missingFiles(of: model) == [model.files[0]])
    #expect(throws: Problem.self) { try store.markInstalled(model) }
  }
}

@Test func localModelPlaceRejectsWrongSize() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = testModel()
    let temporary = try write(Data("abcd".utf8), named: "one", in: base)

    let message = problemMessage { try store.place(temporary, as: model.files[0], of: model) }
    #expect(
      message
        == "The downloaded file a/one.bin did not match the published model. Try the download again.")
    #expect(!FileManager.default.fileExists(atPath: temporary.path))
  }
}

@Test func localModelPlaceRejectsWrongHash() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = testModel()
    let temporary = try write(Data("xyz".utf8), named: "one", in: base)

    let message = problemMessage { try store.place(temporary, as: model.files[0], of: model) }
    #expect(
      message
        == "The downloaded file a/one.bin did not match the published model. Try the download again.")
    #expect(!FileManager.default.fileExists(atPath: temporary.path))
  }
}

@Test func localModelPlaceAcceptsUppercaseHash() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let file = LocalModel.File(path: "a/one.bin", bytes: 3, sha256: abcSHA.uppercased())
    let model = testModel(files: [file])
    let temporary = try write(abc, named: "one", in: base)

    try store.place(temporary, as: file, of: model)
    let destination = store.directory(for: model).appendingPathComponent(file.path)
    #expect(try Data(contentsOf: destination) == abc)
    #expect(!FileManager.default.fileExists(atPath: temporary.path))
  }
}

@Test func localModelPlaceCreatesNestedDirectories() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = testModel()
    let temporary = try write(hello, named: "two", in: base)

    try store.place(temporary, as: model.files[1], of: model)
    let destination = store.directory(for: model).appendingPathComponent(model.files[1].path)
    #expect(try Data(contentsOf: destination) == hello)
    #if canImport(Darwin)
      let modelFolder = store.root.appendingPathComponent(model.id)
      let values = try modelFolder.resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true)
    #endif
  }
}

@Test func localModelPlaceRejectsInvalidFile() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let model = testModel()
    let stranger = LocalModel.File(path: "stranger.bin", bytes: 3, sha256: abcSHA)
    let temporary = try write(abc, named: "stranger", in: base)
    #expect(throws: Problem.self) { try store.place(temporary, as: stranger, of: model) }

    let relativeEscape = LocalModel.File(path: "../escaped.bin", bytes: 3, sha256: abcSHA)
    let escapeModel = testModel(files: [relativeEscape])
    let escapeTemp = try write(abc, named: "escape", in: base)
    #expect(throws: Problem.self) { try store.place(escapeTemp, as: relativeEscape, of: escapeModel) }
    #expect(
      !FileManager.default.fileExists(
        atPath: store.root.appendingPathComponent(escapeModel.id).appendingPathComponent("escaped.bin")
          .path))

    let absolute = LocalModel.File(
      path: base.appendingPathComponent("absolute.bin").path, bytes: 3, sha256: abcSHA)
    let absoluteModel = testModel(files: [absolute])
    let absoluteTemp = try write(abc, named: "absolute", in: base)
    #expect(throws: Problem.self) { try store.place(absoluteTemp, as: absolute, of: absoluteModel) }
    #expect(!FileManager.default.fileExists(atPath: absolute.path))
  }
}

@Test func localModelStoreRemovesAllRevisions() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let first = testModel(revision: "revision-1")
    let second = testModel(revision: "revision-2")
    let other = testModel(id: "other-model")

    try store.place(
      try write(abc, named: "r1a", in: downloads), as: first.files[0], of: first)
    try store.place(
      try write(hello, named: "r1b", in: downloads), as: first.files[1], of: first)
    try store.markInstalled(first)
    try store.place(
      try write(abc, named: "r2", in: downloads), as: second.files[0], of: second)
    try store.place(
      try write(abc, named: "other", in: downloads), as: other.files[0], of: other)

    try store.remove(first)
    #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent(first.id).path))
    #expect(
      FileManager.default.fileExists(
        atPath: store.root.appendingPathComponent(other.id).appendingPathComponent(other.revision)
          .path))

    try store.remove(first)
    let absent = testModel(id: "never-downloaded")
    try store.remove(absent)
  }
}

@Test func localModelStoreSeparatesRevisions() throws {
  try withTempDirectory { base in
    let store = LocalModelStore(root: base.appendingPathComponent("models"))
    let downloads = base.appendingPathComponent("downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    let old = testModel(revision: "revision-1")
    let new = testModel(revision: "revision-2")

    try store.place(try write(abc, named: "one", in: downloads), as: old.files[0], of: old)
    try store.place(try write(hello, named: "two", in: downloads), as: old.files[1], of: old)
    try store.markInstalled(old)
    #expect(store.state(of: old) == .installed)
    #expect(store.state(of: new) == .missing)
    #expect(store.missingFiles(of: new).count == 2)
  }
}

/// Size alone does not prove a file is the published one, so every catalog file pins a hash.
@Test func localModelCatalogPinsAHashForEveryFile() {
  let hex = Set("0123456789abcdef")
  for model in LocalModels.all {
    for file in model.files {
      let hash = file.sha256
      #expect(hash.count == 64 && hash.allSatisfy(hex.contains), "\(model.id) \(file.path)")
    }
  }
}

@Test func localModelPlaceRemovesTheDownloadWhenItCannotBeMoved() throws {
  let base = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-place-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let store = LocalModelStore(root: base.appendingPathComponent("models"))
  let file = LocalModel.File(
    path: "a/one.bin", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let model = LocalModel(
    id: "blocked-model", title: "Blocked", shortTitle: "Blocked", languages: ["nb"],
    runtime: .parakeetV3, repository: "example/blocked", revision: "revision-1", files: [file],
    creator: "Test", license: "MIT", licenseURL: URL(string: "https://example.com/license")!,
    sourceURL: URL(string: "https://example.com/source")!, summary: "Fixture model.")
  // A plain file where the model's folder belongs, so the folder cannot be created.
  try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
  try Data("x".utf8).write(to: store.root.appendingPathComponent(model.id))
  let download = base.appendingPathComponent("download.tmp")
  try Data("abc".utf8).write(to: download)

  #expect(throws: (any Error).self) { try store.place(download, as: file, of: model) }
  #expect(!FileManager.default.fileExists(atPath: download.path))

  // A file the model does not list is refused, and its download goes too.
  let stray = LocalModel.File(path: "a/two.bin", bytes: 3, sha256: file.sha256)
  try Data("abc".utf8).write(to: download)
  #expect(throws: (any Error).self) { try store.place(download, as: stray, of: model) }
  #expect(!FileManager.default.fileExists(atPath: download.path))
}

/// CC BY 4.0 asks for the creator of the work and of the work it was adapted from.
@Test func localModelCreditsNameTheUpstreamModel() {
  #expect(
    LocalModels.model("klang-pianissimo-no")?.credit
      == "Pianissimo Norwegian by Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA, licensed CC BY 4.0.")
  #expect(
    LocalModels.model("klang-pianissimo-da")?.credit
      == "Pianissimo Danish by Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA, licensed CC BY 4.0.")
  #expect(
    LocalModels.model("parakeet-tdt-v3")?.credit
      == "Parakeet v3 by NVIDIA, Core ML conversion by FluidInference, licensed CC BY 4.0.")
}

/// Klang publishes no Core ML build of Swedish Pianissimo, so the catalog uses a community
/// conversion. Its credit names Klang, the model Klang fine-tuned and who converted it, and a
/// Swedish speaker is offered it before the generic model.
@Test func localModelCatalogOffersSwedishPianissimo() {
  #expect(
    LocalModels.model("klang-pianissimo-sv")?.credit
      == "Pianissimo Swedish by Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA, Core ML conversion by magnushjelm, licensed CC BY 4.0.")
  #expect(
    LocalModels.matching(languages: ["sv-SE"]).map(\.id) == ["klang-pianissimo-sv", "parakeet-tdt-v3"])
  #expect(
    LocalModels.model("klang-pianissimo-sv")?.sourceURL.absoluteString
      == "https://huggingface.co/magnushjelm/pianissimo-sv-coreml")
}

/// Klang's Norwegian model writes Bokmål unless its language prompt asks for Nynorsk. The prompt
/// follows the dictation language, and its files are part of the download.
@Test func localModelChoosesNynorskFromTheDictationLanguage() throws {
  let norwegian = try #require(LocalModels.model("klang-pianissimo-no"))
  #expect(norwegian.promptIndex(for: "nn-NO") == 104)
  #expect(norwegian.promptIndex(for: "nn") == 104)
  #expect(norwegian.promptIndex(for: "nb-NO") == nil)
  #expect(norwegian.promptIndex(for: "") == nil)
  #expect(norwegian.files.contains { $0.path == "Prompt.mlmodelc/weights/weight.bin" })
  #expect(norwegian.summary == "Norwegian speech recognition by Klang. Writes Bokmål, or Nynorsk when that is the dictation language.")

  let danish = try #require(LocalModels.model("klang-pianissimo-da"))
  #expect(danish.promptIndex(for: "nn-NO") == nil)

  var options = Options()
  options.route = .apple
  options.model = norwegian.id
  options.languageChoices = ["nn-NO"]
  #expect(options.localModelLanguageNote == nil)
  options.languageChoices = ["sv-SE"]
  #expect(options.localModelLanguageNote != nil)
}

// Windows for a model that takes at most fifteen seconds: a leftover too short to recognize joins
// the window before it.
@Test func audioWindowsAbsorbAShortTail() {
  func pcm(seconds: Double) -> Data {
    var data = Data()
    for index in 0..<Int(seconds * 16_000) {
      let value = Int16(index % 2 == 0 ? 3_000 : -3_000)
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
  }
  let plain = AudioSegments.ranges(in: pcm(seconds: 14.5), seconds: 14)
  #expect(plain.count == 2)
  #expect(plain.last?.count == 16_000)

  let whole = pcm(seconds: 14.5)
  #expect(AudioSegments.ranges(in: whole, seconds: 14, absorbingTailUnder: 1) == [0..<whole.count])

  let longer = pcm(seconds: 16)
  #expect(
    AudioSegments.ranges(in: longer, seconds: 14, absorbingTailUnder: 1)
      == AudioSegments.ranges(in: longer, seconds: 14))
  let short = pcm(seconds: 0.5)
  #expect(AudioSegments.ranges(in: short, seconds: 14, absorbingTailUnder: 1) == [0..<short.count])
  #expect(AudioSegments.ranges(in: Data(), seconds: 14, absorbingTailUnder: 1).isEmpty)

  // Only the last window can absorb the tail; the windows before it stay as they were.
  let three = pcm(seconds: 28.5)
  let threePlain = AudioSegments.ranges(in: three, seconds: 14)
  #expect(threePlain.count == 3)
  #expect(
    AudioSegments.ranges(in: three, seconds: 14, absorbingTailUnder: 1)
      == [threePlain[0], threePlain[1].lowerBound..<three.count])

  // A tail of exactly one second is long enough to stand alone.
  let boundary = pcm(seconds: 15)
  let boundaryPlain = AudioSegments.ranges(in: boundary, seconds: 14)
  #expect(boundaryPlain.last?.count == 32_000)
  #expect(AudioSegments.ranges(in: boundary, seconds: 14, absorbingTailUnder: 1) == boundaryPlain)
}

// What dictation says when the selected model cannot be used.
@Test func localModelStoreSaysWhyAModelCannotBeUsed() throws {
  let base = FileManager.default.temporaryDirectory
    .appendingPathComponent("yapperly-model-note-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let store = LocalModelStore(root: base.appendingPathComponent("models"))
  let abc = LocalModel.File(
    path: "one.bin", bytes: 3,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let hello = LocalModel.File(
    path: "two.bin", bytes: 5,
    sha256: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
  func model(_ files: [LocalModel.File]) -> LocalModel {
    LocalModel(
      id: "fixture", title: "Fixture", shortTitle: "Fixture", languages: ["nb"],
      runtime: .parakeetV3, repository: "example/fixture", revision: "r1", files: files,
      creator: "Test", license: "MIT", licenseURL: URL(string: "https://example.com/l")!,
      sourceURL: URL(string: "https://example.com/s")!, summary: "Fixture model.")
  }
  let earlier = model([abc])
  let current = model([abc, hello])
  #expect(store.unusableNote(for: earlier) == "Download Fixture in Settings to dictate with it.")

  try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  let temporary = base.appendingPathComponent("download")
  try Data("abc".utf8).write(to: temporary)
  try store.place(temporary, as: abc, of: earlier)
  try store.markInstalled(earlier)
  #expect(store.unusableNote(for: earlier) == nil)
  // The same install after the catalog entry gained a file.
  #expect(
    store.unusableNote(for: current)
      == "Part of Fixture is missing. Download the rest in Settings to dictate with it.")
}
