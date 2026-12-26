import Cocoa

extension DesktopApp {
  /// Validate on the main queue, then wait only on the worker that will modify Homebrew.
  func authorizeMutation(_ start: () -> Bool) -> Bool {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard DispatchQueue.main.sync(execute: start) else { return false }
    security.waitForCommands()
    return true
  }

  /// Call after the operation-specific checks, immediately before mutation.
  func beginPackageExecution(record: Record, requestID: String, update: UpdateQuit? = nil) -> Bool {
    guard operation.beginExecution(requestID, update: update) else { return false }
    if update != nil { updateQueue.started(record["packages"] as? [Record] ?? []) }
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
    let wasRunning = operation.phase == .running
    guard operation.complete(requestID) else { return false }
    var completed = event
    // After execution starts, even a thrown error belongs to results on screen and on replay.
    if wasRunning, event["kind"] as? String == "error" {
      completed["kind"] = "result"
      completed["executionError"] = completed.removeValue(forKey: "message") ?? "Homebrew could not complete the operation."
      completed["packages"] = [Record]()
      if webRecovery.operationKind == "cleanup", let id = webRecovery.cleanupID {
        completed["recoveryID"] = id
        completed["pendingCleanup"] = true
      }
    }
    if wasRunning { updateQueue.finished(snapshot: completed["snapshot"] as? Record) }
    completed["requestID"] = requestID
    sendUpdate(completed)
    security.finishOperation(hasFreshSnapshot: completed["snapshot"] is Record)
    return true
  }
}
