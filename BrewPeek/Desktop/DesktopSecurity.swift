import WebKit

extension DesktopApp {
  /// Trust can be partially saved even when the command fails. Recheck independently of Update.
  func refreshSecurityAfterTrustChange(_ displayed: SecuritySnapshotContext?, storedID: String?,
    revision: String, brew: String) {
    guard !terminating, security.scheduleTrustRecheck(displayed, storedID: storedID, revision: revision, brew: brew)
    else { return }
    if security.context?.id != displayed?.id { loadReport() }
    runPendingSecurityScan()
  }

  /// Start only the request registered before this snapshot was handed to WebKit.
  func startSecurityRefresh(_ snapshot: Record) {
    guard let id = snapshot["snapshotID"] as? String, security.context?.id == id else { return }
    if security.latest != nil { security.replay() }
    else { runPendingSecurityScan() }
  }

  func finishSecurityForRefresh(succeeded: Bool) {
    if succeeded {
      security.reset(context: security.context)
    } else {
      // The existing snapshot and trust revision are still on screen.
      runPendingSecurityScan()
    }
  }

  func runPendingSecurityScan() {
    guard !terminating, !installingAppUpdate, !operation.phase.isMutatingHomebrew,
      availability.refreshState != .refreshing, !menuChecks.needsInventory else { return }
    security.startPending()
  }

  func deliverSecurityReport(_ report: Record, snapshotID: String, sequence: Int) {
    guard !terminating, pageReady, !webRecovery.isRecovering else { return }
    web.callAsyncJavaScript(
      "window.setSecurityCheck(report, snapshotID, deliverySequence)",
      arguments: ["report": report, "snapshotID": snapshotID, "deliverySequence": sequence], in: nil, in: .page
    ) { result in
      if case .failure(let error) = result { NSLog("Security UI delivery failed: %@", error.localizedDescription) }
    }
  }
}
