#if os(iOS)
  import ActivityKit
  import AppIntents
  import Foundation

  public struct ListeningActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
      public enum Phase: String, Codable { case listening, transcribing }
      public var phase: Phase
      public init(phase: Phase = .listening) { self.phase = phase }
    }
    public var sessionID: UUID
    public var startedAt: Date
    public init(sessionID: UUID = UUID(), startedAt: Date = Date()) {
      self.sessionID = sessionID
      self.startedAt = startedAt
    }
  }

  public enum ListeningActivityAction: Sendable {
    case stop
    case cancel
  }

  @available(iOS 17.0, *)
  public struct StopDictationActivityIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Finish Dictation"
    public static let description = IntentDescription("Stops the active Yapperly dictation and finishes transcription.")
    @Parameter(title: "Session ID") public var sessionID: String

    public init() { self.sessionID = "" }
    public init(sessionID: UUID) { self.sessionID = sessionID.uuidString }

    @MainActor public func perform() async throws -> some IntentResult {
      if let id = UUID(uuidString: sessionID) {
        if let handler = ListeningActivityController.onActivityAction {
          handler(id, .stop)
        } else {
          await ListeningActivityController.endOrphaned(sessionID: id)
        }
      }
      return .result()
    }
  }

  @available(iOS 17.0, *)
  public struct CancelDictationActivityIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Cancel Dictation"
    public static let description = IntentDescription("Cancels the active Yapperly dictation without keeping the recording.")
    @Parameter(title: "Session ID") public var sessionID: String

    public init() { self.sessionID = "" }
    public init(sessionID: UUID) { self.sessionID = sessionID.uuidString }

    @MainActor public func perform() async throws -> some IntentResult {
      if let id = UUID(uuidString: sessionID) {
        if let handler = ListeningActivityController.onActivityAction {
          handler(id, .cancel)
        } else {
          await ListeningActivityController.endOrphaned(sessionID: id)
        }
      }
      return .result()
    }
  }

  @available(iOS 16.2, *)
  @MainActor public enum ListeningActivityController {
    public static var onActivityAction: (@MainActor (UUID, ListeningActivityAction) -> Void)?
    private static var current: Activity<ListeningActivityAttributes>?
    private struct Transfer: @unchecked Sendable {
      let activity: Activity<ListeningActivityAttributes>
    }
    public static func start(sessionID: UUID = UUID()) async throws -> String {
      let activity = try Activity.request(
        attributes: ListeningActivityAttributes(sessionID: sessionID, startedAt: Date()),
        content: ActivityContent(
          state: ListeningActivityAttributes.ContentState(phase: .listening), staleDate: nil),
        pushType: nil)
      current = activity
      return activity.id
    }
    public static func transcribing(_ id: String) async {
      guard let activity = currentActivity(id) else { return }
      let transfer = Transfer(activity: activity)
      await Task.detached {
        let content = ActivityContent(
          state: ListeningActivityAttributes.ContentState(phase: .transcribing), staleDate: nil)
        await transfer.activity.update(content)
      }.value
    }
    public static func end(_ id: String) async {
      guard let activity = currentActivity(id) else { return }
      let transfer = Transfer(activity: activity)
      await Task.detached {
        await transfer.activity.end(nil, dismissalPolicy: .immediate)
      }.value
      if current?.id == id { current = nil }
    }
    /// Ends any Live Activity for `sessionID` when a button tap wakes a freshly launched app
    /// that no longer owns the recording session.
    public static func endOrphaned(sessionID: UUID) async {
      let matching = Activity<ListeningActivityAttributes>.activities.filter {
        $0.attributes.sessionID == sessionID
      }
      for activity in matching {
        let transfer = Transfer(activity: activity)
        await Task.detached {
          await transfer.activity.end(nil, dismissalPolicy: .immediate)
        }.value
        if current?.id == activity.id { current = nil }
      }
    }
    private static func currentActivity(_ id: String) -> Activity<ListeningActivityAttributes>? {
      if current?.id == id { return current }
      return Activity<ListeningActivityAttributes>.activities.first { $0.id == id }
    }
  }
#endif
