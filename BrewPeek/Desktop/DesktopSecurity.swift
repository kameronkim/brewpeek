import Cocoa
import WebKit

struct SecuritySnapshotContext {
  let id: String
  var revision: String? = nil
}

struct SecurityScanState {
  var inventory: Inventory?
  var context: SecuritySnapshotContext?
  var generation: UUID?
  var interrupted: SecuritySnapshotContext?
  var latest: (snapshotID: String, report: Record)?
  var pendingScan: (brew: String?, version: String?)?

  mutating func pauseForRefresh() {
    generation = nil
    inventory?.cancel(waitForExit: false)
    inventory = nil
  }

  mutating func reset(context: SecuritySnapshotContext? = nil) {
    let old = inventory
    self = SecurityScanState(context: context)
    old?.cancel(waitForExit: false)
  }

  mutating func begin(_ context: SecuritySnapshotContext) -> UUID {
    reset(context: context)
    let owner = UUID()
    generation = owner
    return owner
  }

  mutating func complete(_ report: Record, owner: UUID) -> Bool {
    guard generation == owner, let context else { return false }
    pendingScan = nil
    latest = (context.id, report)
    generation = nil
    inventory = nil
    return true
  }
}

extension DesktopApp {
  func cancelSecurityRefresh() { security.reset() }

  /// Called under the package-operation lock immediately before approved trust writes.
  func invalidateSecurityForTrustChange(revision: String) -> SecuritySnapshotContext? {
    guard var context = security.context else { cancelSecurityRefresh(); return nil }
    context.revision = revision
    let owner = security.begin(context)
    publishSecurityReport(["scope": "formulae", "status": "checking"], context: context, owner: owner)
    return context
  }

  /// Trust can be partially saved even when the command fails. Recheck independently of Update.
  func refreshSecurityAfterTrustChange(_ displayed: SecuritySnapshotContext?, storedID: String?,
    revision: String, brew: String) {
    guard !terminating, security.context?.id == displayed?.id,
      security.context?.revision == displayed?.revision, let id = storedID ?? displayed?.id else { return }
    let context = SecuritySnapshotContext(id: id, revision: revision)
    security.reset(context: context)
    if id != displayed?.id { loadReport() }
    startSecurityRefresh([
      "snapshotID": context.id, "securityCheck": ["scope": "formulae", "status": "checking"],
    ], using: Inventory(brew: brew))
  }

  /// Record the inventory before handing it to WebKit; execution can start before its callback.
  func observeSecuritySnapshot(_ snapshot: Record, brew: String? = nil) {
    guard let id = snapshot["snapshotID"] as? String, security.context?.id != id else { return }
    security.reset(context: SecuritySnapshotContext(id: id))
    // Another refresh can invalidate the WebKit completion before the scanner starts.
    if (snapshot["securityCheck"] as? Record)?["status"] as? String == "checking" {
      security.pendingScan = (brew, (snapshot["environment"] as? Record)?["brewVersion"] as? String)
    }
  }

  func suspendSecurityForOperation() {
    let context = security.context
    cancelSecurityRefresh()
    security.interrupted = context
  }

  /// An operation can finish without a replacement snapshot (execution or refresh failure).
  func finishInterruptedSecurity(hasFreshSnapshot: Bool) {
    let context = security.interrupted
    security.interrupted = nil
    guard !hasFreshSnapshot, let context, !terminating else { return }
    do { try InventoryStore.markSecurityFailed(snapshotID: context.id, at: output) }
    catch { NSLog("Could not invalidate the stored security result: %@", error.localizedDescription) }
    let owner = security.begin(context)
    publishSecurityReport([
      "scope": "formulae", "status": "failed",
      "error": "The inventory could not be refreshed after the package operation. Refresh before checking security again.",
    ], context: context, owner: owner)
  }

  /// A separate scan is needed after an explicit trust change within the same snapshot.
  func startSecurityRefresh(_ snapshot: Record, using suppliedInventory: Inventory? = nil) {
    guard !terminating, !installingAppUpdate, operation.phase != .running,
      let snapshotID = snapshot["snapshotID"] as? String,
      let context = security.context, context.id == snapshotID else { return }
    if let latest = security.latest, latest.snapshotID == snapshotID {
      deliverSecurityReport(latest.report, snapshotID: snapshotID)
      return
    }
    guard
      (snapshot["securityCheck"] as? Record)?["status"] as? String == "checking",
      security.generation == nil else { return }
    let version = (snapshot["environment"] as? Record)?["brewVersion"] as? String
    if security.pendingScan == nil || suppliedInventory != nil { security.pendingScan = (suppliedInventory?.brew, version) }
    runPendingSecurityScan(using: suppliedInventory)
  }

  func finishSecurityForRefresh(succeeded: Bool) {
    if succeeded {
      security.reset(context: security.context)
    } else {
      // The existing snapshot and trust revision are still on screen.
      runPendingSecurityScan()
    }
  }

  private func runPendingSecurityScan(using suppliedInventory: Inventory? = nil) {
    guard !terminating, !installingAppUpdate, operation.phase != .running, inventoryRefreshState != "refreshing",
      let context = security.context, security.generation == nil, let request = security.pendingScan else { return }
    let owner = security.begin(context)
    let inventory: Inventory
    do { inventory = try suppliedInventory ?? Inventory(brew: request.brew ?? Inventory.locateBrew()) }
    catch {
      publishSecurityReport([
        "status": "failed", "scope": "formulae", "error": error.localizedDescription,
      ], context: context, owner: owner)
      return
    }
    security.inventory = inventory
    security.pendingScan = (inventory.brew, request.version)
    let destination = output
    securityCommands.enter()
    DispatchQueue.global(qos: .utility).async {
      let report = FormulaSecurity.check(inventory: inventory, supportCache: FormulaSecurity.supportCache, brewVersion: request.version)
      self.securityCommands.leave()
      // A deferred scan starts with the snapshot ID as its revision. Trust changes replace it.
      do {
        try InventoryStore.saveSecurity(report, snapshotID: context.id, revision: context.revision ?? context.id,
          to: destination) { !inventory.isCancelled }
      } catch { NSLog("Could not cache the security result: %@", error.localizedDescription) }
      DispatchQueue.main.async {
        self.publishSecurityReport(report, context: context, owner: owner)
      }
    }
  }

  private func publishSecurityReport(_ report: Record, context: SecuritySnapshotContext, owner: UUID) {
    guard !terminating, security.complete(report, owner: owner) else { return }
    deliverSecurityReport(report, snapshotID: context.id)
  }

  func restoreSecurityReport() {
    if let latest = security.latest {
      deliverSecurityReport(latest.report, snapshotID: latest.snapshotID)
    }
  }

  private func deliverSecurityReport(_ report: Record, snapshotID: String) {
    guard pageReady, !webRecovery.isRecovering else { return }
    // Keep a page-independent high-water mark: queued WebKit calls cannot revoke
    // a newer delivery, even when trust refresh keeps the same snapshot ID.
    securityDeliverySequence += 1
    web.callAsyncJavaScript(
      "window.setSecurityCheck(report, snapshotID, deliverySequence)",
      arguments: ["report": report, "snapshotID": snapshotID, "deliverySequence": securityDeliverySequence], in: nil, in: .page
    ) { result in
      if case .failure(let error) = result { NSLog("Security UI delivery failed: %@", error.localizedDescription) }
    }
  }
}
