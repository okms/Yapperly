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

private enum TestFailure: Error { case failed, restore }

@Test func failedRollbackIsVisibleToTheCaller() {
  let failure = #expect(throws: TransactionRollbackFailure.self) {
    try TransactionalCommit.run(
      operations: [{ throw TestFailure.failed }],
      rollback: [{ throw TestFailure.restore }])
  }
  #expect(failure?.rollbackFailures.count == 1)
  #expect(failure?.operation.isEmpty == false)
}
