import Testing
import YapperCore

@Test func failedSettingsCommitRestoresPreviouslyAppliedValues() {
  var state = ["old-key", "old-options", "old-login"]
  #expect(throws: TestFailure.self) {
    try TransactionalCommit.run(
      operations: [
        { state[0] = "new-key" },
        { state[1] = "new-options" },
        {
          state[2] = "partial-login"
          throw TestFailure.failed
        },
      ],
      rollback: [
        { state[0] = "old-key" },
        { state[1] = "old-options" },
        { state[2] = "old-login" },
      ])
  }
  #expect(state == ["old-key", "old-options", "old-login"])
}

private enum TestFailure: Error { case failed }
