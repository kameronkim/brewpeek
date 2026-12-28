import Cocoa

extension DesktopApp {
  /// This is the sole trust-writing path, reached only through the dedicated confirmation token.
  func startUpdateTrust(_ plan: UpgradeTrustPlan, requestID: String) {
    guard let control = operation.beginPreparation(requestID: requestID, operation: "trust") else { return }
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      let revision = UUID().uuidString
      var displayed: SecuritySnapshotContext?
      var storedID: String?
      do {
        let process = BrewProcess(brew: plan.brew)
        var trusted = false
        try HomebrewOperationLock.withLock(at: destination) {
          let fresh = try UpgradeTrust.inspect(plan.keys, process: process, control: control)
          let blocked = fresh.filter(\.requiresApproval)
          let approved = Set(plan.targets.map(\.fingerprint))
          guard blocked.allSatisfy({ approved.contains($0.fingerprint) }) else {
            DispatchQueue.main.async {
              self.operation.publishPlan(.trust(UpgradeTrustPlan(keys: plan.keys, brew: plan.brew, targets: blocked)), requestID: requestID, changed: true)
            }
            return
          }
          let allowed = self.authorizeMutation {
            guard self.operation.beginTrustWrite(requestID) else { return false }
            displayed = self.security.invalidateForTrustChange(revision: revision)
            self.sendUpdate(["kind": "trusting", "requestID": requestID])
            return true
          }
          guard allowed else { return }
          storedID = try InventoryStore.beginSecurityRecheck(revision: revision, at: destination)
          for target in blocked {
            let result = try process.command(["trust", "--" + target.type, target.name])
            guard result.0 == 0 else {
              throw InventoryError(message: "Homebrew could not finish the approved trust changes. Some entries may already be saved.\n" + result.1)
            }
          }
          trusted = true
        }
        guard trusted else { return }
        DispatchQueue.main.async {
          guard self.operation.finishTrustWrite(requestID) else { return }
          self.prepareUpdate(keys: plan.keys, requestID: requestID, brew: plan.brew)
          self.refreshSecurityAfterTrustChange(displayed, storedID: storedID, revision: revision, brew: plan.brew)
        }
      } catch {
        DispatchQueue.main.async {
          guard self.finishPackageOperation(["kind":"error", "message":error.localizedDescription], requestID: requestID) else { return }
          self.refreshSecurityAfterTrustChange(displayed, storedID: storedID, revision: revision, brew: plan.brew)
        }
      }
    }
  }
}
