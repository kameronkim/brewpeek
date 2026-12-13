import Cocoa

extension DesktopApp {
  func preparePackageRemoval(key: String, requestID: String) {
    operation.preparePlan(requestID: requestID, operation: "uninstall") { control, destination in
      if let task = try RemovalTaskStore.load(at: destination), task.root.package.id != key {
        throw InventoryError(
          message: "Finish or discard the saved cleanup task before starting another uninstall.")
      }
      return .uninstall(
        try PackageRemoval(brew: Inventory.locateBrew()).prepare(key: key, control: control))
    }
  }

  func startPackageRemoval(_ plan: PackageRemovalPlan, requestID: String) {
    guard let control = operation.beginPreparation(
      requestID: requestID, rechecking: true, message: "Rechecking the selected package…") else { return }
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let removal = PackageRemoval(brew: try Inventory.locateBrew())
        try HomebrewOperationLock.withLock(at: destination) {
          if let task = try RemovalTaskStore.load(at: destination),
            task.root.package.id != plan.package.id
          {
            throw InventoryError(
              message: "Another saved cleanup task exists. Review it before continuing.")
          }
          let fresh = try removal.prepare(key: plan.package.id, control: control)
          let shouldStart = self.authorizeMutation {
            guard self.operation.acceptRecheckedPlan(
              .uninstall(fresh), unchanged: fresh.fingerprint == plan.fingerprint,
              requestID: requestID
            ) else { return false }
            let active = self.runningApps(for: [fresh.package])
            guard active.isEmpty else {
              guard self.operation.finishPreparation(requestID) else { return false }
              self.sendUpdate([
                "kind": "error", "runningApps": active, "requestID": requestID,
                "message": "Close these apps before uninstalling: "
                  + active.joined(separator: ", "),
              ])
              return false
            }
            return self.beginPackageExecution(record: fresh.record, requestID: requestID)
          }
          guard shouldStart else { return }
          let task = RemovalTask(fresh)
          try RemovalTaskStore.save(task, at: destination)
          var result = try removal.execute(fresh) { event in
            var event = event
            event["requestID"] = requestID
            DispatchQueue.main.async { self.sendUpdate(event) }
          }
          RemovalTaskStore.finishPreservingResult(task, result: &result, at: destination)
          self.refreshInventoryAfterOperation(requestID: requestID,
            to: &result, inventory: removal.engine.inventory, destination: destination,
            invalidatingSizes: Set(fresh.packages.map(\.id)), installedInfo: removal.engine.latestInstalledInfo)
          result["retryKeys"] = [fresh.package.id]
          let command = [removal.engine.inventory.brew] + fresh.uninstallArguments
          result["command"] =
            "HOMEBREW_NO_AUTOREMOVE=1 "
            + command
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(
              separator: " ")
          if (result["packages"] as? [Record])?.first?["actualVersion"] as? String
            == "Not installed"
          {
            result.removeValue(forKey: "command")
          }
          self.deliverPackageResult(result, requestID: requestID)
        }
      } catch {
        self.deliverPackageError(error, requestID: requestID, recoverRemoval: true)
      }
    }
  }

  func restorePendingRemoval() {
    guard !recoveryChecked, !busy, inventoryRefreshState == "idle",
      let control = operation.beginRecoveryInspection() else { return }
    recoveryChecked = true
    auxiliaryBusy = true
    sendUpdate(["kind": "recoveryChecking"])
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result<Record?, Error> {
        try HomebrewOperationLock.withLock(at: destination) {
          guard let task = try RemovalTaskStore.load(at: destination) else { return nil }
          let removal = PackageRemoval(brew: try Inventory.locateBrew())
          var result = try removal.recoveryResult(task, control: control)
          RemovalTaskStore.finishPreservingResult(task, result: &result, at: destination)
          return result
        }
      }
      DispatchQueue.main.async {
        guard self.operation.finishRecoveryInspection(control) else { return }
        self.auxiliaryBusy = false
        switch result {
        case .success(let record): self.sendUpdate(record ?? ["kind": "recoveryEmpty"])
        case .failure(let error):
          self.sendUpdate(["kind": "recoveryError", "message": error.localizedDescription])
        }
      }
    }
  }

  func prepareSavedCleanup(id: String, requestID: String) {
    operation.preparePlan(requestID: requestID, operation: "cleanup") { control, destination in
      guard let task = try RemovalTaskStore.load(at: destination), task.id == id else {
        throw InventoryError(message: "The saved cleanup task changed. Refresh before retrying.")
      }
      return .cleanup(
        try PackageRemoval(brew: Inventory.locateBrew()).prepareCleanup(task, control: control))
    }
  }

  func startSavedCleanup(_ plan: CleanupPlan, requestID: String) {
    guard let control = operation.beginPreparation(
      requestID: requestID, rechecking: true, operation: "cleanup",
      message: "Rechecking remaining dependencies…") else { return }
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let removal = PackageRemoval(brew: try Inventory.locateBrew())
        try HomebrewOperationLock.withLock(at: destination) {
          guard let task = try RemovalTaskStore.load(at: destination), task.id == plan.task.id
          else {
            throw InventoryError(message: "The saved cleanup task changed. Review it again.")
          }
          let fresh = try removal.prepareCleanup(task, control: control)
          let shouldStart = self.authorizeMutation {
            guard self.operation.acceptRecheckedPlan(
              .cleanup(fresh), unchanged: fresh.fingerprint == plan.fingerprint,
              requestID: requestID
            ) else { return false }
            return self.beginPackageExecution(record: fresh.record, requestID: requestID)
          }
          guard shouldStart else { return }
          var result = try removal.executeCleanup(fresh) { event in
            var event = event
            event["requestID"] = requestID
            DispatchQueue.main.async { self.sendUpdate(event) }
          }
          RemovalTaskStore.finishPreservingResult(
            task, result: &result, at: destination, cleanup: true)
          self.refreshInventoryAfterOperation(requestID: requestID,
            to: &result, inventory: removal.engine.inventory, destination: destination,
            invalidatingSizes: Set(fresh.packages.map(\.id)), installedInfo: removal.engine.latestInstalledInfo)
          self.deliverPackageResult(result, requestID: requestID)
        }
      } catch {
        self.deliverPackageError(error, requestID: requestID, recoverRemoval: true)
      }
    }
  }

  func discardSavedCleanup(id: String, requestID: String) {
    guard operation.beginDiscard(requestID: requestID) else { return }
    webRecovery.operationKind = "cleanup-discard"
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        try HomebrewOperationLock.withLock(at: destination) {
          try RemovalTaskStore.clear(at: destination, id: id)
        }
      }
      DispatchQueue.main.async {
        guard self.operation.finishDiscard(requestID) else { return }
        switch result {
        case .success:
          self.sendUpdate(["kind": "cleanupDiscarded", "requestID": requestID])
        case .failure(let error):
          self.sendUpdate([
            "kind": "error", "operation": "cleanup-discard",
            "message": error.localizedDescription, "requestID": requestID,
          ])
        }
      }
    }
  }
}
