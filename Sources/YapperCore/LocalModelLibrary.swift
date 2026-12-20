import Foundation
import Observation

/// One catalog model as a settings screen shows it.
public enum LocalModelStatus: Equatable, Sendable {
  /// Nothing usable on disk.
  case missing
  /// A download is running. `fraction` is 0...1 of the model's total bytes.
  case downloading(fraction: Double)
  case installed
  /// The last download or removal failed with this user-facing message. Files that finished may
  /// be on disk: the next download continues after them, and removing the model deletes them.
  case failed(String)
}

/// The downloaded-model state behind the settings screens: what is installed, what is downloading
/// and how far along it is. One instance per app, used on the main actor.
@MainActor
@Observable
public final class LocalModelLibrary {
  public let models: [LocalModel]
  /// Status by model id. A model without an entry is `.missing`.
  public private(set) var statuses: [String: LocalModelStatus] = [:]
  /// Called on the main actor after every change to `statuses`, for screens that do not use Observation.
  @ObservationIgnored public var onChange: (@MainActor () -> Void)?

  @ObservationIgnored private let store: LocalModelStore
  @ObservationIgnored private let downloader: LocalModelDownloader
  @ObservationIgnored private var activeTokens: [String: Int] = [:]
  @ObservationIgnored private var downloadTasks: [Int: DownloadRecord] = [:]
  @ObservationIgnored private var removalTasks: [Int: RemovalRecord] = [:]
  @ObservationIgnored private var nextToken = 0
  @ObservationIgnored private var nextRemovalToken = 0

  public init(
    store: LocalModelStore, downloader: LocalModelDownloader? = nil,
    models: [LocalModel] = LocalModels.all
  ) {
    self.store = store
    self.downloader = downloader ?? LocalModelDownloader(store: store)
    self.models = models
    refresh()
  }

  public func status(of model: LocalModel) -> LocalModelStatus {
    statuses[model.id] ?? .missing
  }

  /// Reads the disk again for every model that is not downloading.
  public func refresh() {
    for model in models {
      if case .downloading = status(of: model) { continue }
      // Files that a pending removal is about to delete say nothing about the model.
      if removalTasks.values.contains(where: { $0.modelID == model.id }) { continue }
      let state = store.state(of: model)
      if state == .installed {
        setStatus(.installed, for: model.id)
      } else if case .failed = status(of: model) {
        continue
      } else if case .partial = state {
        // Left by a download that failed in an earlier run, or that the app did not live to finish.
        // A model that was complete before has gained files in a newer catalog, or lost some.
        setStatus(
          .failed(store.wasInstalled(model) ? Self.incomplete : Self.unfinished), for: model.id)
      } else {
        setStatus(.missing, for: model.id)
      }
    }
  }

  /// Starts a download unless this model is already downloading or installed.
  public func download(_ model: LocalModel) {
    switch status(of: model) {
    case .downloading, .installed:
      return
    case .missing, .failed:
      break
    }
    nextToken += 1
    let token = nextToken
    activeTokens[model.id] = token
    setStatus(.downloading(fraction: 0), for: model.id)
    let downloader = self.downloader
    // A removal that is still waiting for an earlier download would delete what this one installs.
    let removals = removalTasks.values.filter { $0.modelID == model.id }.map(\.task)
    let task = Task { @MainActor [weak self] in
      for removal in removals { await removal.value }
      guard let self else { return }
      let outcome: DownloadOutcome
      do {
        try Task.checkCancellation()
        try await downloader.install(model) { fraction in
          Task { @MainActor in
            self.publishProgress(fraction, modelID: model.id, token: token)
          }
        }
        outcome = .success
      } catch is CancellationError {
        outcome = .cancelled
      } catch {
        outcome = .failure(error.localizedDescription)
      }
      self.finishDownload(modelID: model.id, token: token, outcome: outcome)
    }
    downloadTasks[token] = DownloadRecord(modelID: model.id, task: task)
  }

  /// Stops a running download and deletes what it had fetched. A model that was complete before
  /// keeps its files: cancelling then stops only the download of the files it is missing. After a
  /// Remove that has not finished yet, the files go as Remove asked.
  public func cancel(_ model: LocalModel) {
    guard case .downloading = status(of: model) else { return }
    let id = model.id
    let removing = removalTasks.values.contains { $0.modelID == id && $0.deletesFiles }
    guard store.wasInstalled(model), !removing else {
      remove(model)
      return
    }
    activeTokens[id] = nil
    let tasks = downloadTasks.values.filter { $0.modelID == id }.map(\.task)
    for task in tasks { task.cancel() }
    setStatus(.failed(Self.incomplete), for: id)

    // A download started next waits for the stopped one, as it does after a removal. The
    // transfers stop too, so a file that finished as Cancel landed does not restart the download.
    nextRemovalToken += 1
    let removalID = nextRemovalToken
    let downloader = self.downloader
    let stopTask = Task { @MainActor [weak self] in
      for task in tasks { await task.value }
      await downloader.discard(model)
      self?.finishRemoval(removalID, modelID: id, failure: nil)
    }
    removalTasks[removalID] = RemovalRecord(modelID: id, deletesFiles: false, task: stopTask)
  }

  /// Stops any download of this model and deletes its files.
  public func remove(_ model: LocalModel) {
    let id = model.id
    activeTokens[id] = nil
    let tasks = downloadTasks.values.filter { $0.modelID == id }.map(\.task)
    for task in tasks { task.cancel() }
    setStatus(.missing, for: id)

    // With nothing running the files go at once. Either way the transfers are told to stop and
    // to delete what they hold, and a download that follows waits for that.
    if tasks.isEmpty {
      do {
        try store.remove(model)
      } catch {
        setStatus(.failed(error.localizedDescription), for: id)
      }
    }
    discardTransfers(of: model, after: tasks, removingFiles: !tasks.isEmpty)
  }

  /// Continues downloads that kept going, or finished, while nobody was waiting for them: after
  /// a relaunch, or a return from the background. Call it when the app starts and when it comes
  /// to the front.
  public func adoptTransfers() async {
    for model in models where isIdle(model) {
      guard store.wasStarted(model) else {
        // Not wanted: at most the leftovers of a download cancelled as its last file arrived.
        discardTransfers(of: model, after: [], removingFiles: false)
        continue
      }
      guard store.state(of: model) != .installed else { continue }
      if await downloader.hasUnattendedTransfers(model), isIdle(model) { download(model) }
    }
  }

  private func isIdle(_ model: LocalModel) -> Bool {
    switch status(of: model) {
    case .downloading, .installed: return false
    case .missing, .failed: break
    }
    return !removalTasks.values.contains { $0.modelID == model.id }
  }

  private func discardTransfers(
    of model: LocalModel, after tasks: [Task<Void, Never>], removingFiles: Bool
  ) {
    let id = model.id
    nextRemovalToken += 1
    let removalID = nextRemovalToken
    let store = self.store
    let downloader = self.downloader
    let removalTask = Task { @MainActor [weak self] in
      for task in tasks {
        await task.value
      }
      await downloader.discard(model)
      do {
        if removingFiles { try store.remove(model) }
        self?.finishRemoval(removalID, modelID: id, failure: nil)
      } catch {
        self?.finishRemoval(
          removalID, modelID: id, failure: error.localizedDescription)
      }
    }
    removalTasks[removalID] = RemovalRecord(
      modelID: id, deletesFiles: removingFiles, task: removalTask)
  }

  /// Returns once no download is running. Tests use this to wait for a download to end.
  public func settle() async {
    while true {
      let tasks = downloadTasks.values.map(\.task) + removalTasks.values.map(\.task)
      if tasks.isEmpty { return }
      for task in tasks {
        await task.value
      }
    }
  }

  static let unfinished = "The download did not finish."
  static let incomplete = "Part of this model is missing. Try again to download the rest."

  private struct DownloadRecord {
    let modelID: String
    let task: Task<Void, Never>
  }

  /// A pending removal, or a stopped download that a new one waits for without deleting anything.
  private struct RemovalRecord {
    let modelID: String
    let deletesFiles: Bool
    let task: Task<Void, Never>
  }

  private enum DownloadOutcome {
    case success
    case cancelled
    case failure(String)
  }

  private func setStatus(_ status: LocalModelStatus, for id: String) {
    let current = statuses[id] ?? .missing
    if current == status {
      if statuses[id] == nil { statuses[id] = status }
      return
    }
    statuses[id] = status
    onChange?()
  }

  private func publishProgress(_ fraction: Double, modelID: String, token: Int) {
    guard activeTokens[modelID] == token else { return }
    guard case .downloading(let current) = statuses[modelID] ?? .missing else { return }
    let value = min(max(fraction, 0), 1)
    guard value >= current else { return }
    if value >= current + 0.01 || value >= 1 {
      setStatus(.downloading(fraction: value), for: modelID)
    }
  }

  private func finishDownload(modelID: String, token: Int, outcome: DownloadOutcome) {
    downloadTasks[token] = nil
    guard activeTokens[modelID] == token else { return }
    activeTokens[modelID] = nil
    switch outcome {
    case .success:
      setStatus(.installed, for: modelID)
    case .cancelled:
      setStatus(.missing, for: modelID)
    case .failure(let message):
      setStatus(.failed(message), for: modelID)
    }
  }

  private func finishRemoval(_ removalID: Int, modelID: String, failure: String?) {
    removalTasks[removalID] = nil
    guard let failure, activeTokens[modelID] == nil else { return }
    setStatus(.failed(failure), for: modelID)
  }
}
