#if os(iOS)
  import ActivityKit
  import Foundation

  public struct ListeningActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
      public enum Phase: String, Codable { case listening, transcribing }
      public var phase: Phase
      public init(phase: Phase = .listening) { self.phase = phase }
    }
    public var sessionID: UUID
    public init(sessionID: UUID = UUID()) { self.sessionID = sessionID }
  }

  @available(iOS 16.2, *)
  @MainActor public enum ListeningActivityController {
    private static var current: Activity<ListeningActivityAttributes>?
    private struct Transfer: @unchecked Sendable {
      let activity: Activity<ListeningActivityAttributes>
    }
    public static func start() async throws -> String {
      let activity = try Activity.request(
        attributes: ListeningActivityAttributes(sessionID: UUID()),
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
    private static func currentActivity(_ id: String) -> Activity<ListeningActivityAttributes>? {
      if current?.id == id { return current }
      return Activity<ListeningActivityAttributes>.activities.first { $0.id == id }
    }
  }
#endif
