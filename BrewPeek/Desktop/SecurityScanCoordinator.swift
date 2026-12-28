import Foundation

struct SecuritySnapshotContext: Equatable {
  let id: String
  var revision: String? = nil
}

/// Owns the displayed inventory scan on the main queue. Workers only wait for command exit.
final class SecurityScanCoordinator {
  private let output: URL
  private let deliver: (Record, String, Int) -> Void
  private let commands = DispatchGroup()
  private var deliverySequence = 0
  private var pending: (brew: String?, version: String?)?
  private var interrupted: SecuritySnapshotContext?

  private(set) var context: SecuritySnapshotContext?
  private(set) var inventory: Inventory?
  private(set) var generation: UUID?
  private(set) var latest: (snapshotID: String, report: Record)?

  init(output: URL, deliver: @escaping (Record, String, Int) -> Void) {
    self.output = output
    self.deliver = deliver
  }

  deinit {
    inventory?.cancel(waitForExit: false)
  }

  /// Pause the command but retain the request in case the refresh or app installation fails.
  func pause(afterExit: (() -> Void)? = nil) {
    generation = nil
    inventory?.cancel(waitForExit: false)
    inventory = nil
    if let afterExit { commands.notify(queue: .main, execute: afterExit) }
  }

  func waitForCommands() {
    commands.wait()
  }

  func reset(context: SecuritySnapshotContext? = nil) {
    pause()
    self.context = context
    pending = nil
    interrupted = nil
    latest = nil
  }

  /// Register the request before WebKit delivery. Its callback can be superseded by another refresh.
  func observe(_ snapshot: Record, brew: String? = nil) {
    guard let id = snapshot["snapshotID"] as? String else { return }
    if context?.id != id { reset(context: SecuritySnapshotContext(id: id)) }
    if pending == nil, latest == nil,
      (snapshot["securityCheck"] as? Record)?["status"] as? String == "checking" {
      pending = (brew, (snapshot["environment"] as? Record)?["brewVersion"] as? String)
    }
  }

  /// Called under the package-operation lock immediately before approved trust writes.
  func invalidateForTrustChange(revision: String) -> SecuritySnapshotContext? {
    guard var context else { reset(); return nil }
    context.revision = revision
    let owner = begin(context)
    complete(["scope": "formulae", "status": "checking"], owner: owner)
    return context
  }

  func scheduleTrustRecheck(_ displayed: SecuritySnapshotContext?, storedID: String?,
    revision: String, brew: String) -> Bool {
    guard context == displayed, let id = storedID ?? displayed?.id else { return false }
    reset(context: SecuritySnapshotContext(id: id, revision: revision))
    pending = (brew, nil)
    return true
  }

  func suspendForOperation() {
    let previous = context
    reset()
    interrupted = previous
  }

  /// An operation can finish without a replacement snapshot (execution or refresh failure).
  func finishOperation(hasFreshSnapshot: Bool) {
    let previous = interrupted
    interrupted = nil
    guard !hasFreshSnapshot, let previous else { return }
    do { try InventoryStore.markSecurityFailed(snapshotID: previous.id, at: output) }
    catch { NSLog("Could not invalidate the stored security result: %@", error.localizedDescription) }
    let owner = begin(previous)
    complete([
      "scope": "formulae", "status": "failed",
      "error": "The inventory could not be refreshed after the package operation. Refresh before checking security again.",
    ], owner: owner)
  }

  func startPending() {
    guard let context, generation == nil, let request = pending else { return }
    let owner = begin(context)
    let inventory: Inventory
    do { inventory = Inventory(brew: try request.brew ?? Inventory.locateBrew()) }
    catch {
      complete(["status": "failed", "scope": "formulae", "error": error.localizedDescription], owner: owner)
      return
    }
    self.inventory = inventory
    pending = (inventory.brew, request.version)
    commands.enter()
    DispatchQueue.global(qos: .utility).async { [commands, output, weak self] in
      let report = FormulaSecurity.check(inventory: inventory, supportCache: FormulaSecurity.supportCache,
        brewVersion: request.version)
      // Homebrew mutations wait for the command only. Saving and UI delivery check their own ownership.
      commands.leave()
      do {
        try InventoryStore.saveSecurity(report, snapshotID: context.id, revision: context.revision ?? context.id,
          to: output) { !inventory.isCancelled }
      } catch { NSLog("Could not cache the security result: %@", error.localizedDescription) }
      DispatchQueue.main.async { [weak self] in
        self?.complete(report, owner: owner)
      }
    }
  }

  func begin(_ context: SecuritySnapshotContext) -> UUID {
    reset(context: context)
    let owner = UUID()
    generation = owner
    return owner
  }

  @discardableResult
  func complete(_ report: Record, owner: UUID) -> Bool {
    guard generation == owner, let context else { return false }
    pending = nil
    latest = (context.id, report)
    generation = nil
    inventory = nil
    replay()
    return true
  }

  func replay() {
    guard let latest else { return }
    // Never reset this counter. A trust recheck can reuse the same snapshot ID.
    deliverySequence += 1
    deliver(latest.report, latest.snapshotID, deliverySequence)
  }
}
