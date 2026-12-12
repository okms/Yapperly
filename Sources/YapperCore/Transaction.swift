import Foundation

/// Applies related settings updates and restores completed updates if a later write fails.
public enum TransactionalCommit {
  public static func run(
    operations: [() throws -> Void], rollback: [() -> Void]
  ) throws {
    precondition(operations.count == rollback.count)
    var completed = 0
    do {
      for operation in operations {
        try operation()
        completed += 1
      }
    } catch {
      // A failing operation may have changed part of its target before it throws.
      let rollbackCount = min(completed + 1, rollback.count)
      for index in (0..<rollbackCount).reversed() { rollback[index]() }
      throw error
    }
  }
}
