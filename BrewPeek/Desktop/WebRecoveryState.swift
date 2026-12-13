import Foundation

/// Display recovery is independent of native worker ownership and never restarts a command.
struct WebRecoveryState {
  var isRecovering = false
  var isLoading = false
  var isRestoring = false
  var pendingEvent: Record?
  var lastResult: Record?
  var operationKind = "update"
  var keys: [String] = []

  mutating func remember(_ event: Record) {
    let kind = event["kind"] as? String
    if let operation = event["operation"] as? String { operationKind = operation }
    if let plan = event["plan"] as? Record {
      operationKind = plan["operation"] as? String ?? "update"
    }
    if kind == "started" { lastResult = nil }
    if kind == "reopenFinished", event["message"] == nil,
      let id = event["resultID"] as? String, lastResult?["requestID"] as? String == id,
      let token = event["token"] as? String, var targets = lastResult?["reopenApps"] as? [String: Record] {
      targets.removeValue(forKey: token)
      lastResult?["reopenApps"] = targets
    }
    if kind == "result" {
      var result = event
      result.removeValue(forKey: "snapshot")
      lastResult = result
    } else if kind == "cleanupDiscarded", var result = lastResult {
      for key in ["recoveryID", "pendingCleanup", "recovered"] { result.removeValue(forKey: key) }
      lastResult = result
    }
    if kind == "checking" || kind == "cancelled" || kind == "cleanupDiscarded" {
      pendingEvent = nil
    }
    if kind == "error" || kind == "appQuitRequested" || (isRecovering && kind == "plan") {
      var pending = event
      pending["operation"] = operationKind
      pending["retryKeys"] = keys
      pendingEvent = pending
    }
    if kind == "result" || kind == "started" { pendingEvent = nil }
  }

  func replayEvents(plan: PackageOperationPlan?, requestID: String?) -> [Record] {
    var events: [Record] = []
    if let result = lastResult { events.append(result) }
    if let pending = pendingEvent {
      if pending["kind"] as? String != "plan" {
        events.append(["kind": "checking", "operation": operationKind])
      }
      events.append(pending)
    } else if let plan {
      events.append(["kind": "plan", "plan": plan.record, "requestID": requestID ?? ""])
    }
    return events
  }

  mutating func beginRecovery() {
    isRestoring = false
    isRecovering = true
    isLoading = false
  }

  /// Keep the displayed prompt while its request still awaits Retry or Cancel.
  mutating func finishRecovery(retainingErrorFor requestID: String? = nil) {
    isRestoring = false
    isRecovering = false
    isLoading = false
    if requestID == nil || pendingEvent?["kind"] as? String == "plan"
      || pendingEvent?["requestID"] as? String != requestID {
      pendingEvent = nil
    }
  }
}
