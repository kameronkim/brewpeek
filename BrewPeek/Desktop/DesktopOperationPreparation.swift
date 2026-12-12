import Cocoa

extension DesktopApp {
  func cancelUpdatePreparation() {
    if operation.isPreparing || !busy { operation.quitRequests.removeAll() }
    operation.blockedUpdateToken = nil
    if operation.isPreparing {
      // Keep ownership until the worker acknowledges cancellation; do not admit another task yet.
      operation.cancelledRequestID = operation.requestID
      operation.plan = nil
      operation.control?.cancel()
    } else if !busy {
      operation.requestID = nil
      operation.plan = nil
      sendUpdate(["kind": "cancelled"])
    }
  }

  /// Register read-only work before notifying the web UI, on the main queue.
  func beginPackagePreparation(
    requestID: String, rechecking: Bool = false,
    operation: String? = nil, message: String? = nil
  ) -> UpgradePreparation {
    reportLoadID = nil
    let control = self.operation.beginPreparation(requestID: requestID, rechecking: rechecking)
    var event: Record = ["kind": "checking", "requestID": requestID]
    if let operation { event["operation"] = operation }
    if let message { event["message"] = message }
    sendUpdate(event)
    return control
  }

  /// The worker owns the lock; only its current request may publish a plan or failure.
  func preparePackagePlan(
    requestID: String, operation: String,
    prepare: @escaping (UpgradePreparation, URL) throws -> PackageOperationPlan
  ) {
    let control = beginPackagePreparation(requestID: requestID, operation: operation)
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try HomebrewOperationLock.withLock(at: destination) { try prepare(control, destination) } }
      DispatchQueue.main.async {
        switch result {
        case .success(let plan):
          self.publishPackagePlan(plan, requestID: requestID)
        case .failure(let error):
          if let required = error as? UpgradeTrustRequired {
            self.publishPackagePlan(.trust(required.plan), requestID: requestID)
            return
          }
          guard self.finishPreparation(requestID) else { return }
          self.sendUpdate([
            "kind": "error", "message": error.localizedDescription, "requestID": requestID,
          ])
        }
      }
    }
  }

  /// Shared by initial preparation and changed-plan confirmation, on the main queue.
  func publishPackagePlan(
    _ plan: PackageOperationPlan, requestID: String, changed: Bool = false
  ) {
    guard finishPreparation(requestID) else { return }
    operation.plan = plan
    var event: Record = ["kind": "plan", "plan": plan.record, "requestID": requestID]
    if changed { event["changed"] = true }
    sendUpdate(event)
  }

  /// Preserve cancellation ownership and require confirmation again if the plan changed.
  func acceptRecheckedPlan(
    _ plan: PackageOperationPlan, unchanged: Bool, requestID: String
  ) -> Bool {
    guard isCurrentPreparation(requestID) else {
      _ = finishPreparation(requestID)
      return false
    }
    guard unchanged else {
      publishPackagePlan(plan, requestID: requestID, changed: true)
      return false
    }
    return true
  }

  /// Validate on the main queue, then wait only on the worker that will modify Homebrew.
  func authorizeMutation(_ start: () -> Bool) -> Bool {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard DispatchQueue.main.sync(execute: start) else { return false }
    securityCommands.wait()
    return true
  }

  /// Call after the operation-specific checks, immediately before mutation.
  func beginPackageExecution(record: Record, requestID: String) -> Bool {
    guard isCurrentPreparation(requestID) else {
      _ = finishPreparation(requestID)
      return false
    }
    suspendSecurityForOperation()
    operation.phase = .running
    operation.control = nil
    sendUpdate(["kind": "started", "plan": record, "requestID": requestID])
    return true
  }

  /// Runs on the main queue, including the final cancellation gate before mutation.
  func isCurrentPreparation(_ requestID: String) -> Bool {
    operation.ownsPreparation(requestID)
  }

  func finishPreparation(_ requestID: String) -> Bool {
    switch operation.finishPreparation(requestID) {
    case .obsolete: return false
    case .cancelled:
      sendUpdate(["kind": "cancelled", "requestID": requestID])
      return false
    case .ready: return true
    }
  }
  /// Called by the worker after Homebrew has returned and its outcomes are known.
  func refreshInventoryAfterOperation(requestID: String, to result: inout Record,
    inventory: Inventory, destination: URL, invalidatingSizes: Set<String>, installedInfo: Record?) {
    DispatchQueue.main.async {
      self.sendUpdate(["kind": "refreshingInventory", "requestID": requestID])
    }
    OperationInventory.append(to: &result, inventory: inventory, destination: destination,
      invalidatingSizes: invalidatingSizes, installedInfo: installedInfo)
  }

  func deliverPackageResult(_ result: Record, requestID: String) {
    DispatchQueue.main.async {
      self.finishPackageOperation(result, requestID: requestID)
    }
  }

  func deliverPackageError(_ error: Error, requestID: String, recoverRemoval: Bool) {
    DispatchQueue.main.async {
      let event: Record = ["kind": "error", "message": error.localizedDescription]
      let accepted = self.finishPackageOperation(event, requestID: requestID)
      guard accepted && recoverRemoval else { return }
      self.recoveryChecked = false
      self.restorePendingRemoval()
    }
  }

  /// Complete only the operation that still owns the native state, on the main queue.
  @discardableResult
  func finishPackageOperation(_ event: Record, requestID: String) -> Bool {
    guard operation.requestID == requestID else { return false }
    if operation.isPreparing, !finishPreparation(requestID) { return false }
    guard operation.complete(requestID) else { return false }
    var completed = event
    completed["requestID"] = requestID
    sendUpdate(completed)
    finishInterruptedSecurity(hasFreshSnapshot: completed["snapshot"] is Record)
    return true
  }
}
