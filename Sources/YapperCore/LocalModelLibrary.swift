import Foundation
import Observation

/// One catalog model as a settings screen shows it.
public enum LocalModelStatus: Equatable, Sendable {
  /// Not usable yet. Files from an interrupted download may be on disk; the next download keeps them.
  case missing
  /// A download is running. `fraction` is 0...1 of the model's total bytes.
  case downloading(fraction: Double)
  case installed
  /// The last download or removal failed with this user-facing message.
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

  public init(
    store: LocalModelStore, downloader: LocalModelDownloader? = nil,
    models: [LocalModel] = LocalModels.all
  ) {
    self.store = store
    self.downloader = downloader ?? LocalModelDownloader(store: store)
    self.models = models
  }

  public func status(of model: LocalModel) -> LocalModelStatus {
    statuses[model.id] ?? .missing
  }

  /// Reads the disk again for every model that is not downloading.
  public func refresh() {
    fatalError("Not implemented.")
  }

  /// Starts a download unless this model is already downloading or installed.
  public func download(_ model: LocalModel) {
    _ = model
    fatalError("Not implemented.")
  }

  /// Stops a running download. Completed files stay on disk so the next download resumes after them.
  public func cancel(_ model: LocalModel) {
    _ = model
    fatalError("Not implemented.")
  }

  /// Stops any download of this model and deletes its files.
  public func remove(_ model: LocalModel) {
    _ = model
    fatalError("Not implemented.")
  }

  /// Returns once no download is running. Tests use this to wait for a download to end.
  public func settle() async {
    fatalError("Not implemented.")
  }
}
