import Foundation

/// Applies related settings updates and restores completed updates if a later write fails.
public enum TransactionalCommit {
  public static func run(
    operations: [() throws -> Void], rollback: [() throws -> Void]
  ) throws {
    precondition(operations.count == rollback.count)
    var completed = 0
    do {
      for operation in operations {
        try operation()
        completed += 1
      }
    } catch {
      let operationMessage = error.localizedDescription
      var rollbackMessages: [String] = []
      // A failing operation may have changed part of its target before it throws.
      let rollbackCount = min(completed + 1, rollback.count)
      for index in (0..<rollbackCount).reversed() {
        do { try rollback[index]() }
        catch { rollbackMessages.append(error.localizedDescription) }
      }
      if !rollbackMessages.isEmpty {
        throw TransactionRollbackFailure(
          operation: operationMessage, rollbackFailures: rollbackMessages)
      }
      throw error
    }
  }
}

public struct TransactionRollbackFailure: LocalizedError, Sendable {
  public let operation: String
  public let rollbackFailures: [String]
  public var errorDescription: String? {
    "Settings could not be saved. The previous settings could not be fully restored. "
      + rollbackFailures.joined(separator: " ")
      + " Original error: " + operation
  }

  public init(operation: String, rollbackFailures: [String]) {
    self.operation = operation
    self.rollbackFailures = rollbackFailures
  }
}
