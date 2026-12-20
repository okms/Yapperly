import CryptoKit
import Foundation

/// A downloadable on-device speech model. Listing a model here does not mean it is installed.
public struct LocalModel: Sendable, Equatable, Identifiable {
  public enum Runtime: String, Sendable, Equatable { case parakeetV3 }
  public struct File: Sendable, Equatable {
    /// Relative path inside the model folder, "/"-separated.
    public let path: String
    public let bytes: Int64
    /// Lowercase hex SHA-256 of the file at the pinned revision.
    public let sha256: String
    public init(path: String, bytes: Int64, sha256: String) {
      self.path = path
      self.bytes = bytes
      self.sha256 = sha256
    }
  }
  public let id: String
  public let title: String
  public let shortTitle: String
  /// Lowercase primary language subtags, e.g. ["nb", "no"].
  public let languages: [String]
  public let runtime: Runtime
  /// Hugging Face repo id, e.g. "KlangAI/pianissimo-no-coreml".
  public let repository: String
  /// Pinned commit SHA of that repo.
  public let revision: String
  public let files: [File]
  public let creator: String
  public let license: String
  public let licenseURL: URL
  public let sourceURL: URL
  public let summary: String
  /// Prompt index by primary language subtag, for a model that chooses its output language with
  /// a prompt model beside the encoder. A language the model writes without one is not listed.
  public let prompts: [String: Int]

  public init(
    id: String,
    title: String,
    shortTitle: String,
    languages: [String],
    runtime: Runtime,
    repository: String,
    revision: String,
    files: [File],
    creator: String,
    license: String,
    licenseURL: URL,
    sourceURL: URL,
    summary: String,
    prompts: [String: Int] = [:]
  ) {
    self.id = id
    self.title = title
    self.shortTitle = shortTitle
    self.languages = languages
    self.runtime = runtime
    self.repository = repository
    self.revision = revision
    self.files = files
    self.creator = creator
    self.license = license
    self.licenseURL = licenseURL
    self.sourceURL = sourceURL
    self.summary = summary
    self.prompts = prompts
  }

  /// The prompt that makes the model write `language`, for models that choose their output
  /// language with one. Nil when the model writes that language without a prompt, or not at all.
  public func promptIndex(for language: String) -> Int? {
    prompts[Self.primarySubtag(of: language)]
  }

  /// The attribution line the settings screens show.
  public var credit: String { "\(title) by \(creator), licensed \(license)." }
  /// Sum of `files` sizes.
  public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
  /// https://huggingface.co/<repository>/resolve/<revision>/<path>, with each path component percent-encoded.
  public func url(for file: File) -> URL {
    let encoded = file.path.split(separator: "/")
      .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
      .joined(separator: "/")
    return URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(encoded)")!
  }
  /// True when the primary subtag of a BCP 47 tag ("nb-NO", "nb_NO", "NB") is in `languages`. An empty tag is false.
  public func supports(language tag: String) -> Bool {
    let primary = Self.primarySubtag(of: tag)
    return !primary.isEmpty && languages.contains(primary)
  }

  private static func primarySubtag(of tag: String) -> String {
    tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased() ?? ""
  }
}

public enum LocalModels {
  /// The identifier of Apple's built-in on-device recognizer, which is not a downloadable model.
  public static let appleSpeech = "apple-speech"

  public static let all: [LocalModel] = [
    LocalModel(
      id: "klang-pianissimo-no",
      title: "Pianissimo Norwegian",
      shortTitle: "Pianissimo",
      languages: ["nb", "no", "nn"],
      runtime: .parakeetV3,
      repository: "KlangAI/pianissimo-no-coreml",
      revision: "d93fe7c49d87ab03355507324a58118990a025a3",
      files: pianissimoNorwegianFiles,
      creator: "Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA",
      license: "CC BY 4.0",
      licenseURL: URL(string: "https://creativecommons.org/licenses/by/4.0/")!,
      sourceURL: URL(string: "https://huggingface.co/KlangAI/pianissimo-no-coreml")!,
      summary:
        "Norwegian speech recognition by Klang. Writes Bokmål, or Nynorsk when that is the dictation language.",
      // Bokmål is what the model writes when its prompt model is left out.
      prompts: ["nn": 104]
    ),
    LocalModel(
      id: "klang-pianissimo-da",
      title: "Pianissimo Danish",
      shortTitle: "Pianissimo",
      languages: ["da"],
      runtime: .parakeetV3,
      repository: "KlangAI/pianissimo-da-coreml",
      revision: "9e6213c13d3a91b87f8e4a2310ac77bec45e54ef",
      files: pianissimoDanishFiles,
      creator: "Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA",
      license: "CC BY 4.0",
      licenseURL: URL(string: "https://creativecommons.org/licenses/by/4.0/")!,
      sourceURL: URL(string: "https://huggingface.co/KlangAI/pianissimo-da-coreml")!,
      summary: "Danish speech recognition by Klang."
    ),
    LocalModel(
      id: "klang-pianissimo-sv",
      title: "Pianissimo Swedish",
      shortTitle: "Pianissimo",
      languages: ["sv"],
      runtime: .parakeetV3,
      repository: "magnushjelm/pianissimo-sv-coreml",
      revision: "ff8af835072b77a880991ce2d5402d249f923886",
      files: pianissimoSwedishFiles,
      creator:
        "Klang, fine-tuned from Parakeet TDT 0.6b v3 by NVIDIA, Core ML conversion by magnushjelm",
      license: "CC BY 4.0",
      licenseURL: URL(string: "https://creativecommons.org/licenses/by/4.0/")!,
      sourceURL: URL(string: "https://huggingface.co/magnushjelm/pianissimo-sv-coreml")!,
      summary: "Swedish speech recognition by Klang, in a community Core ML build."
    ),
    LocalModel(
      id: "parakeet-tdt-v3",
      title: "Parakeet v3",
      shortTitle: "Parakeet",
      languages: ["bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"],
      runtime: .parakeetV3,
      repository: "FluidInference/parakeet-tdt-0.6b-v3-coreml",
      revision: "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
      files: parakeetV3Files,
      creator: "NVIDIA, Core ML conversion by FluidInference",
      license: "CC BY 4.0",
      licenseURL: URL(string: "https://creativecommons.org/licenses/by/4.0/")!,
      sourceURL: URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml")!,
      summary: "Multilingual speech recognition for 25 European languages. Does not include Norwegian."
    ),
  ]

  public static func model(_ id: String) -> LocalModel? {
    all.first { $0.id == id }
  }

  /// Catalog filtering only: models supporting at least one of the tags, in catalog order. No tags returns every model.
  public static func matching(languages tags: [String]) -> [LocalModel] {
    guard !tags.isEmpty else { return all }
    return all.filter { model in tags.contains { model.supports(language: $0) } }
  }
}

/// Where model files live on disk and whether a model is complete. Synchronous file-system work; call it off the main thread for large files.
public struct LocalModelStore: Sendable {
  public enum State: Sendable, Equatable { case missing, partial(bytes: Int64), installed }
  public let root: URL
  public init(root: URL) { self.root = root }

  /// root/<id>/<revision>
  public func directory(for model: LocalModel) -> URL {
    root.appendingPathComponent(model.id).appendingPathComponent(model.revision)
  }

  public func state(of model: LocalModel) -> State {
    let dir = directory(for: model)
    let complete = FileManager.default.fileExists(atPath: dir.appendingPathComponent(".installed").path)
      && model.files.allSatisfy { matches($0, in: dir) }
    if complete { return .installed }
    let present = model.files.filter { matches($0, in: dir) }.reduce(0) { $0 + $1.bytes }
    return present > 0 ? .partial(bytes: present) : .missing
  }

  /// True when this model was completed once. If `state` is then not `.installed`, the catalog
  /// entry has gained files since, or files have gone missing.
  public func wasInstalled(_ model: LocalModel) -> Bool {
    FileManager.default.fileExists(
      atPath: directory(for: model).appendingPathComponent(".installed").path)
  }

  /// What to tell someone who dictates with this model while it cannot be used. Nil when it is
  /// installed.
  public func unusableNote(for model: LocalModel) -> String? {
    if state(of: model) == .installed { return nil }
    return wasInstalled(model)
      ? "Part of \(model.title) is missing. Download the rest in Settings to dictate with it."
      : "Download \(model.title) in Settings to dictate with it."
  }

  /// Files that are absent or have the wrong size, in catalog order.
  public func missingFiles(of model: LocalModel) -> [LocalModel.File] {
    let dir = directory(for: model)
    return model.files.filter { !matches($0, in: dir) }
  }

  /// Creates the model's folder. From then until `remove`, the download counts as wanted.
  public func begin(_ model: LocalModel) throws {
    try prepareFolder(of: model)
    try FileManager.default.createDirectory(
      at: directory(for: model), withIntermediateDirectories: true)
  }

  /// Creates root/<id> and keeps it out of backups: a model can be downloaded again.
  private func prepareFolder(of model: LocalModel) throws {
    var folder = root.appendingPathComponent(model.id)
    guard !FileManager.default.fileExists(atPath: folder.path) else { return }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #if canImport(Darwin)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? folder.setResourceValues(values)
    #endif
  }

  /// True from the start of a download until the model is removed, whatever has arrived so far.
  public func wasStarted(_ model: LocalModel) -> Bool {
    FileManager.default.fileExists(atPath: directory(for: model).path)
  }

  /// Checks a downloaded temporary file against the catalog entry, then moves it into place.
  public func place(_ temporary: URL, as file: LocalModel.File, of model: LocalModel) throws {
    // Whatever goes wrong below, the download does not stay behind in the temporary folder.
    var moved = false
    defer { if !moved { try? FileManager.default.removeItem(at: temporary) } }
    guard model.files.contains(file) else {
      throw Problem("The file \(file.path) is not part of this model.")
    }
    guard !file.path.hasPrefix("/"), !file.path.split(separator: "/").contains("..") else {
      throw Problem("The file path \(file.path) is invalid.")
    }
    let dir = directory(for: model)
    let destination = dir.appendingPathComponent(file.path)
    let attrs = try? FileManager.default.attributesOfItem(atPath: temporary.path)
    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
    let actual = size == file.bytes ? try? sha256(of: temporary) : nil
    guard let actual, actual.lowercased() == file.sha256.lowercased() else {
      throw Problem("The downloaded file \(file.path) did not match the published model. Try the download again.")
    }
    try prepareFolder(of: model)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: destination.path) {
      try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.moveItem(at: temporary, to: destination)
    moved = true
  }

  /// Writes the completion marker. Throws when any file is still missing.
  public func markInstalled(_ model: LocalModel) throws {
    guard missingFiles(of: model).isEmpty else {
      throw Problem("The model download is incomplete.")
    }
    let dir = directory(for: model)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data().write(to: dir.appendingPathComponent(".installed"))
  }

  /// Deletes root/<id> with every revision under it. Not an error when nothing is there.
  public func remove(_ model: LocalModel) throws {
    let dir = root.appendingPathComponent(model.id)
    if FileManager.default.fileExists(atPath: dir.path) {
      try FileManager.default.removeItem(at: dir)
    }
  }

  private func matches(_ file: LocalModel.File, in dir: URL) -> Bool {
    let url = dir.appendingPathComponent(file.path)
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = attrs[.size] as? NSNumber else { return false }
    return size.int64Value == file.bytes
  }
}

/// Hashes a file in chunks so a large download is never loaded into memory whole.
private func sha256(of url: URL) throws -> String {
  let handle = try FileHandle(forReadingFrom: url)
  defer { try? handle.close() }
  var hasher = SHA256()
  while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
    hasher.update(data: chunk)
  }
  return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

private extension LocalModels {
  // KlangAI/pianissimo-no-coreml at revision d93fe7c49d87ab03355507324a58118990a025a3: 21 files, 648782144 bytes.
  // Prompt.mlmodelc is the language prompt that selects Nynorsk.
  static let pianissimoNorwegianFiles: [LocalModel.File] = [
    .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "2f9c4f1ca8c41d5b96c216a73275578f90d8671c6471ca581f9e31d8988d9ec1"),
    .init(path: "Decoder.mlmodelc/coremldata.bin", bytes: 582, sha256: "a4affec3ec30eee0cafa90da8b89d0ca3186a3e62c781f839c29586b9a065327"),
    .init(path: "Decoder.mlmodelc/model.mil", bytes: 13115, sha256: "dc8e78f3c8f019a3060e276c6042986060280f6d11aa5abde6db829d37199993"),
    .init(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23604992, sha256: "9ea2a3575af249844dce0f1e60627a09931f3e3d87f4618a830aa013e4a2b841"),
    .init(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "8676b7e530ff0a9935d08e86050dd1ee654d1f33fe02d48d048ac07a9c4b61c4"),
    .init(path: "Encoder.mlmodelc/coremldata.bin", bytes: 539, sha256: "6a8985e95f933baed69408f122d438a12d9fe5a4f72bda0249bb983d8efde6a7"),
    .init(path: "Encoder.mlmodelc/model.mil", bytes: 964337, sha256: "8acf1031248d68f89bbdcecf8de4a39bacbf305cc59b36d2d8a50f7afcb4e735"),
    .init(path: "Encoder.mlmodelc/weights/weight.bin", bytes: 601840960, sha256: "44f9553f21e6b75bf172ce6425b5c2f994d92193410119c00f09e6720049b51b"),
    .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "2152fd8f064f5a1a37e57928f6b1cd1af91c8bb441efd9c3ee7e9cddbbb71993"),
    .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 619, sha256: "d5e90b657e5dc600c3f1d63bfb44a9830b80d77909db34069f26ef5a2be18b3c"),
    .init(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11782, sha256: "da0da53fbd6acd2532f97b6488766ab1f04f2ab9a192153ac3acaecb2441e91a"),
    .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12642764, sha256: "36b48aca3ed8e0750c6b02ac2d6ca549e28eb4518d0618fe8dc4003b31e403a7"),
    .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "c27aec9bb2c036c446b2437cc7b56efa24d46bca82e0276bbf05e36abd207e5e"),
    .init(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 521, sha256: "52bb8675d11867e13d0350692884ef7c4b841e983925c122a9a419f48ff7d932"),
    .init(path: "Preprocessor.mlmodelc/model.mil", bytes: 26318, sha256: "5a1c1e18e12ef020d578fd9269294c989fe74afaf479abea31dfe1c9e90143aa"),
    .init(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 592384, sha256: "d374edc6e5cdb6e0429cfee7cc43b3a899150c3c3ebc24edcfb460046a3a9bf1"),
    .init(path: "Prompt.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "3846d234a584ee4a57b9b057c4afb17f11001f51097fb0319b0aaedc9c0894fe"),
    .init(path: "Prompt.mlmodelc/coremldata.bin", bytes: 546, sha256: "a7590791993f3b24da802357f79e1e073f949a59fca8526c7633fdb5c9369526"),
    .init(path: "Prompt.mlmodelc/model.mil", bytes: 6764, sha256: "6082adc8ab060c33dfc9a9b1ddf9714c32fff57f3046f3c427890eadfee3e221"),
    .init(path: "Prompt.mlmodelc/weights/weight.bin", bytes: 8923584, sha256: "714865bfa8f43f88154e3cdd3e53be2d61ee461f8e12fc96eedcf3babfc29b6c"),
    .init(path: "parakeet_vocab.json", bytes: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
  ]
  // KlangAI/pianissimo-da-coreml at revision 9e6213c13d3a91b87f8e4a2310ac77bec45e54ef: 18 files, 631355155 bytes
  static let pianissimoDanishFiles: [LocalModel.File] = [
    .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "7bba8f05f6cbd328b5a2d853a7ec552a0538e5e1b614c5755d84b4a0a14d1fad"),
    .init(path: "Decoder.mlmodelc/coremldata.bin", bytes: 560, sha256: "5f5d73300252cf66a6a229017f7392133f9a91220f401f279e361d63ab9799a9"),
    .init(path: "Decoder.mlmodelc/model.mil", bytes: 13116, sha256: "d709c111a8050f956c2e0bef8151201ce46788b3318c8ea99fbcf1d465cb4c71"),
    .init(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23604992, sha256: "1cd3cef64f2e7d4777dff911e319c53a3c290dc66920bdd0981c1a0e3b7f399a"),
    .init(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "34c1ab900ad3d7631422d7f1be892b768c23db93e39eef95ab824f6dd8ca2efd"),
    .init(path: "Encoder.mlmodelc/coremldata.bin", bytes: 484, sha256: "8cbaf7da3433a93afb44130c18a36825d9668a706897df38aea58abfb34d98b2"),
    .init(path: "Encoder.mlmodelc/model.mil", bytes: 960233, sha256: "c276c85e4a898100fb4d3bef2c90b7c5ec8a4ad82f454e90fb46a23e759cb7ff"),
    .init(path: "Encoder.mlmodelc/weights/weight.bin", bytes: 593445952, sha256: "01b7c312d3279119cac5c651dbb8181231e173da44b6046dafd7c9b1eaa58e0a"),
    .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "2fe2c04a97cf60d66487ebf243c06f387ec92893775af5faa81ea5d9f9725445"),
    .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 597, sha256: "399ff3c28224538afbbb116fefdae7aa8f38188eb2e55c6db95e685d9d058e4a"),
    .init(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11783, sha256: "2b1858c5a3c5648b9145a9dc4ff8710ca9ed6e78e214f80bd5be466bc9de210a"),
    .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12642764, sha256: "18d70720039884a14639f5543b7e355a9c2ba97b59408de3a51326d0eaf1ddd8"),
    .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
    .init(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
    .init(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
    .init(path: "Preprocessor.mlmodelc/model.mil", bytes: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
    .init(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
    .init(path: "parakeet_vocab.json", bytes: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
  ]
  // magnushjelm/pianissimo-sv-coreml at revision ff8af835072b77a880991ce2d5402d249f923886: 21 files, 631365103 bytes
  static let pianissimoSwedishFiles: [LocalModel.File] = [
    .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "71ee87b9dc76636c55797ae5ba569768bfd8d81f70760ff363380a20165faaaa"),
    .init(path: "Decoder.mlmodelc/coremldata.bin", bytes: 565, sha256: "44c777d0f545b07d86a2f9f764eadf3f2105930b3b9bef7a76c3a09707ec0e30"),
    .init(path: "Decoder.mlmodelc/metadata.json", bytes: 3429, sha256: "6917a5b3c44b8e1b59fc2540d963bc17816efa0469dba2955d563b13d981aa56"),
    .init(path: "Decoder.mlmodelc/model.mil", bytes: 13110, sha256: "34bd2cc0a00dd7a485f0aa90f58d6b516c94ee8f4842de92aad7b581849df289"),
    .init(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23604992, sha256: "9e34a5cc5da3477cf0e49126f55d4754a6a332b5df52a22812d6ddbd84af0e39"),
    .init(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "5ba634cfa9d2dfe8068b1139802837fa150f6705f87626d723e155fb8e3d4868"),
    .init(path: "Encoder.mlmodelc/coremldata.bin", bytes: 500, sha256: "a3f2bc5cdb7fbe2490addfeab6b02d0df52c072841f5b7928d402e50278556a8"),
    .init(path: "Encoder.mlmodelc/metadata.json", bytes: 2937, sha256: "982b6dcc39e5700b92153f638a69e1124e3e52a4f549adb3d7ca99e33d7bb987"),
    .init(path: "Encoder.mlmodelc/model.mil", bytes: 960233, sha256: "89878c7de37f07c32e0a83dc31e6405ef666d03c3d5477e25a57086b5364270e"),
    .init(path: "Encoder.mlmodelc/weights/weight.bin", bytes: 593445952, sha256: "adb71a2b3f7fea1c93f9f2906cd0176794388c5d635e17de4f65798bd3221af9"),
    .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "68daea88123bb1bed958df781aed9b18829c4d29bf27db2a950ff98c03214890"),
    .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 597, sha256: "7497800778965aea71234f8fd329ec56279478fadc10bca5e028822d7ed31f21"),
    .init(path: "JointDecisionv3.mlmodelc/metadata.json", bytes: 3573, sha256: "0ae2453e73dd53564d051b88874602a96015030f4e0de39d410a7fb3a4f2c321"),
    .init(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11777, sha256: "167357ff6d558349e745047c6e3f610010d047ec21ab6f56df2dbb041f096baa"),
    .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12642764, sha256: "1f841daf3a6ce483ac136cd7a5e48d6071543e7c5eddcbba4525bda74695cb61"),
    .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
    .init(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
    .init(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
    .init(path: "Preprocessor.mlmodelc/model.mil", bytes: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
    .init(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
    .init(path: "parakeet_vocab.json", bytes: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
  ]
  // FluidInference/parakeet-tdt-0.6b-v3-coreml at revision 7dd20fe6b1797d35f5e3307e8b1732d9a178edfe: 21 files, 483105645 bytes
  static let parakeetV3Files: [LocalModel.File] = [
    .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
    .init(path: "Decoder.mlmodelc/coremldata.bin", bytes: 554, sha256: "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
    .init(path: "Decoder.mlmodelc/metadata.json", bytes: 3427, sha256: "a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
    .init(path: "Decoder.mlmodelc/model.mil", bytes: 13110, sha256: "ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
    .init(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23604992, sha256: "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
    .init(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
    .init(path: "Encoder.mlmodelc/coremldata.bin", bytes: 485, sha256: "d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
    .init(path: "Encoder.mlmodelc/metadata.json", bytes: 2921, sha256: "da24da9cca943fb29d7fa8e376d57fca7cb3aa08ca51b956b0b0e56813f087e9"),
    .init(path: "Encoder.mlmodelc/model.mil", bytes: 959769, sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
    .init(path: "Encoder.mlmodelc/weights/weight.bin", bytes: 445187200, sha256: "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"),
    .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
    .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 521, sha256: "f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
    .init(path: "JointDecisionv3.mlmodelc/metadata.json", bytes: 3453, sha256: "d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f"),
    .init(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11775, sha256: "be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d"),
    .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12642764, sha256: "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
    .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
    .init(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
    .init(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
    .init(path: "Preprocessor.mlmodelc/model.mil", bytes: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
    .init(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
    .init(path: "parakeet_vocab.json", bytes: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
  ]
}
