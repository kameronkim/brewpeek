import Foundation

extension DesktopApp {
  func handleUpdate(_ body: Any) {
    guard let request = body as? Record, let action = request["action"] as? String else { return }
    if action == "enqueueUpdate" || action == "dequeueUpdate" {
      operation.changeQueue(request, adding: action == "enqueueUpdate", canReview: availability.canUseCurrentInventory)
      return
    }
    if action == "installAppUpdate" {
      if let offerID = request["offerID"] as? String { installAppUpdate(offerID: offerID) }
      return
    }
    if action == "dismissResults" {
      guard let id = request["resultID"] as? String, webRecovery.lastResult?["resultID"] as? String == id else { return }
      webRecovery.lastResult = nil
      return
    }
    if action == "cancel" {
      guard let id = request["requestID"] as? String, !id.isEmpty else { return }
      operation.cancel(requestID: id, allowDismissal: !availability.busy)
      return
    }
    if action == "scheduleQuit" || action == "cancelScheduledQuit" {
      operation.setUpdateQuit(action: action, request: request, preferences: preferences)
      return
    }
    if action == "reopenUpdatedApp" {
      guard !availability.busy, !operation.hasPlan, let token = request["token"] as? String,
        let resultID = request["resultID"] as? String else { return }
      reopenUpdatedApp(token: token, resultID: resultID)
      return
    }
    if action == "quitUpdateApps" {
      if !availability.busy { requestAppQuit(request, runningApps: matchingRunningApps) }
      return
    }

    guard let id = request["requestID"] as? String, !id.isEmpty else { return }
    // A duplicate message must not interrupt the worker that already owns this ID.
    guard operation.requestID != id else { return }
    guard availability.canUseCurrentInventory, operation.control == nil,
      acceptRequest(action, request, id: id)
    else {
      var event: Record = ["kind": "rejected", "requestID": id]
      // A stale approval cannot consume the plan still awaiting confirmation.
      if let plan = operation.plan, let owner = operation.requestID {
        event["plan"] = plan.record
        event["ownerID"] = owner
      }
      sendUpdate(event)
      return
    }
  }

  private func acceptRequest(_ action: String, _ request: Record, id: String) -> Bool {
    if operation.hasPlan {
      guard let plan = operation.approvedPlan(token: request["token"] as? String) else { return false }
      return acceptApproval(action, request, plan: plan, id: id)
    }

    guard operation.queue.allows(action, keys: request["keys"] as? [String]) else { return false }
    switch action {
    case "prepare", "prepareUninstall", "prepareVersions":
      guard let keys = request["keys"] as? [String], !keys.isEmpty,
        !keys.contains(""), action == "prepare" || keys.count == 1 else { return false }
      if action == "prepare" {
        webRecovery.updateKeys = keys
        operation.quitPreparation.reset()
        prepareUpdate(keys: keys, requestID: id)
      } else if action == "prepareVersions" {
        prepareVersionCleanup(key: keys[0], requestID: id)
      } else {
        preparePackageRemoval(key: keys[0], requestID: id)
      }
    case "prepareCleanup", "prepareDiscardCleanup":
      guard let task = request["recoveryID"] as? String, !task.isEmpty, webRecovery.cleanupID == task else { return false }
      if action == "prepareCleanup" {
        prepareSavedCleanup(id: task, requestID: id)
      } else {
        guard operation.beginPreparation(requestID: id, operation: "cleanup-discard") != nil else { return false }
        operation.publishPlan(.discard(id: task, token: UUID().uuidString), requestID: id)
      }
    default:
      return false
    }
    return true
  }

  private func acceptApproval(_ action: String, _ request: Record, plan: PackageOperationPlan, id: String) -> Bool {
    switch (action, plan) {
    case ("start", .update(let plan)):
      startUpdate(plan, requestID: id)
    case ("startTrust", .trust(let plan)):
      startUpdateTrust(plan, requestID: id)
    case ("startVersions", .versions(let plan)):
      guard let selected = request["versions"] as? [String], plan.accepts(selected) else { return false }
      startVersionCleanup(plan, selected: selected, requestID: id)
    case ("startCleanup", .cleanup(let plan)):
      startSavedCleanup(plan, requestID: id)
    case ("discardCleanup", .discard(let task, _)):
      discardSavedCleanup(id: task, requestID: id)
    case ("startUninstall", .uninstall(let plan)):
      startPackageRemoval(plan, requestID: id)
    default:
      return false
    }
    return true
  }
}
