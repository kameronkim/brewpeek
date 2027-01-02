import Cocoa

/// Display only. Homebrew execution uses argument arrays directly.
func displayCommand(_ arguments: [String]) -> String {
  arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
}

extension DesktopApp {
  /// Validate on the main queue, then wait only on the worker that will modify Homebrew.
  func authorizeMutation(_ start: () -> Bool) -> Bool {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard DispatchQueue.main.sync(execute: start) else { return false }
    security.waitForCommands()
    return true
  }

  /// Recheck ownership and consent in the same main-queue turn as the operation-specific checks.
  func authorizeRecheckedPlan(
    _ plan: PackageOperationPlan, unchanged: Bool, requestID: String, start: () -> Bool
  ) -> Bool {
    authorizeMutation {
      guard operation.acceptRecheckedPlan(plan, unchanged: unchanged, requestID: requestID) else { return false }
      return start()
    }
  }

  /// Call after the operation-specific checks, immediately before mutation.
  func beginPackageExecution(record: Record, requestID: String, update: UpdateQuit? = nil) -> Bool {
    guard operation.beginExecution(requestID, plan: record, update: update) else { return false }
    security.suspendForOperation()
    sendUpdate(["kind": "started", "plan": record, "requestID": requestID])
    return true
  }

  /// Check ownership on delivery, since the worker may have already finished.
  func deliverPackageEvent(_ event: Record, requestID: String) {
    DispatchQueue.main.async {
      guard self.operation.requestID == requestID, self.operation.phase == .running else { return }
      var scoped = event
      scoped["requestID"] = requestID
      self.sendUpdate(scoped)
    }
  }

  /// Called by the worker after Homebrew has returned and its outcomes are known.
  func refreshInventoryAfterOperation(requestID: String, to result: inout Record,
    inventory: Inventory, destination: URL, invalidatingSizes: Set<String>, installedInfo: Record?) {
    deliverPackageEvent(["kind": "refreshingInventory"], requestID: requestID)
    OperationInventory.append(to: &result, inventory: inventory, destination: destination,
      invalidatingSizes: invalidatingSizes, installedInfo: installedInfo)
  }

  func deliverPackageResult(_ result: Record, requestID: String) {
    DispatchQueue.main.async {
      self.finishPackageOperation(result, requestID: requestID)
    }
  }

  func deliverPackageError(
    _ error: Error, requestID: String, recoverRemoval: Bool, savedTaskID: String? = nil
  ) {
    DispatchQueue.main.async {
      var event: Record = ["kind": "error", "message": error.localizedDescription]
      event["removalTaskID"] = savedTaskID
      let accepted = self.finishPackageOperation(event, requestID: requestID)
      guard accepted && recoverRemoval else { return }
      self.recoveryChecked = false
      self.restorePendingRemoval()
    }
  }

  /// Complete only the operation that still owns the native state, on the main queue.
  @discardableResult
  func finishPackageOperation(_ event: Record, requestID: String) -> Bool {
    let cleanupID = webRecovery.operationKind == "cleanup" ? webRecovery.cleanupID : nil
    guard let completed = operation.complete(event, requestID: requestID, cleanupID: cleanupID) else { return false }
    sendUpdate(completed)
    security.finishOperation(hasFreshSnapshot: completed["snapshot"] is Record)
    return true
  }
}
