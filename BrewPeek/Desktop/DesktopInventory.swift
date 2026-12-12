import Cocoa
import WebKit

extension DesktopApp {
  func migrateInventory() {
    do {
      let legacy = output.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Homebrew Report Desktop", isDirectory: true)
      let current = output.deletingLastPathComponent()
      if !FileManager.default.fileExists(atPath: current.path),
        FileManager.default.fileExists(atPath: legacy.path)
      {
        try FileManager.default.moveItem(at: legacy, to: current)
      }
      try InventoryStore.migrateLegacy(to: output)
    } catch {
      // Keep legacy files intact if migration fails; fresh collection can still proceed.
    }
  }

  @objc func refresh() {
    guard !busy, !operation.hasPlan, operation.requestID == nil
    else { return }
    if appUpdates.retryOnRefresh { checkAppVersion(manual: false) }
    security.pauseForRefresh()
    reportLoadID = nil
    recoveryChecked = false
    auxiliaryBusy = true
    inventoryRefreshState = "refreshing"
    refreshButton.isEnabled = false
    refreshButton.isHidden = true
    web.isHidden = !hasDisplayedData
    loading.isHidden = hasDisplayedData
    loadingTitle.stringValue = NSLocalizedString("Loading Homebrew information…", comment: "")
    loadingSpinner.startAnimation(nil)
    sendRefreshState()
    if !pageReady {
      web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }
    let destination = output
    let inventory: Inventory
    do {
      inventory = Inventory(brew: try Inventory.locateBrew())
      collectingInventory = inventory
    } catch {
      finishRefresh(error: error)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        self.securityCommands.wait()
        try inventory.generate(output: destination)
        try InventoryStore.migrateLegacy(to: destination)
        DispatchQueue.main.async {
          self.finishRefresh()
        }
      } catch {
        DispatchQueue.main.async {
          self.finishRefresh(error: error)
        }
      }
    }
  }
  func finishRefresh(error: Error? = nil) {
    collectingInventory = nil
    auxiliaryBusy = false
    inventoryRefreshState = error == nil ? "idle" : "failed"
    finishSecurityForRefresh(succeeded: error == nil)
    refreshButton.isEnabled = true
    if webRecovery.isRecovering {
      reloadTerminatedWebContentIfReady()
      if let error { showError(error.localizedDescription) }
      return
    }
    if let error {
      showLoadingFailure(useSavedData: true)
      sendRefreshState()
      showError(error.localizedDescription)
    } else {
      loadReport()
    }
  }
  func sendRefreshState() {
    guard pageReady else { return }
    web.callAsyncJavaScript(
      "window.setRefreshState(state)",
      arguments: ["state": inventoryRefreshState], in: nil, in: .page
    ) { _ in }
  }

  func loadReport() {
    guard pageReady else { return }
    let requestID = UUID()
    reportLoadID = requestID
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result<Record?, Error> {
        guard FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return InventoryStore.displaySnapshot(try InventoryStore.load(destination))
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.reportLoadID == requestID, self.pageReady else { return }
        switch result {
        case .success(let snapshot):
          guard let snapshot else {
            if self.inventoryRefreshState != "refreshing" { self.showLoadingFailure() }
            return
          }
          self.observeSecuritySnapshot(snapshot)
          self.web.isHidden = false
          self.web.callAsyncJavaScript(
            """
            window.setInventory(snapshot, { relaunchView, cached: refreshState !== 'idle' });
            window.setRefreshState(refreshState);
            return true;
            """,
            arguments: ["snapshot": snapshot, "refreshState": self.inventoryRefreshState,
              "relaunchView": self.relaunchView as Any? ?? NSNull()], in: nil,
            in: .page
          ) { [weak self] result in
            guard let self, self.reportLoadID == requestID, self.pageReady else { return }
            if case .failure(let error) = result {
              self.showLoadingFailure()
              self.showError(error.localizedDescription)
            } else {
              self.relaunchView = nil
              self.hasDisplayedData = true
              self.loadingSpinner.stopAnimation(nil)
              self.loading.isHidden = true
              self.web.isHidden = false
              self.restoreWebOperationState()
              self.restorePendingRemoval()
              self.startSecurityRefresh(snapshot)
            }
          }
        case .failure(let error):
          // A corrupt saved snapshot must not interrupt the fresh collection.
          if self.inventoryRefreshState == "refreshing" { return }
          self.showLoadingFailure()
          self.showError(error.localizedDescription)
        }
      }
    }
  }
  func showLoadingFailure(useSavedData: Bool = false) {
    if webRecovery.isRecovering {
      // The native worker still owns its request until it finishes.
      guard !auxiliaryBusy, operation.phase == .idle else { return }
      reportLoadID = nil
      webRecovery.finishRecovery()
      operation.plan = nil
      operation.requestID = nil
      pageReady = false
      hasDisplayedData = false
      web.isHidden = true
      loading.isHidden = false
    }
    loadingSpinner.stopAnimation(nil)
    if hasDisplayedData {
      loading.isHidden = true
      web.isHidden = false
      return
    }
    if useSavedData, pageReady, FileManager.default.fileExists(atPath: output.path) {
      loadReport()
      return
    }
    loadingTitle.stringValue = NSLocalizedString(
      "Could not load the inventory. Please refresh to try again.", comment: "")
    refreshButton.isHidden = false
  }
}
