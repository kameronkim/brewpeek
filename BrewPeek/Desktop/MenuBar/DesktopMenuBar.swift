import AppKit
import MenuBarKit

extension DesktopApp {
  var menuBar: MenuBar { MenuBar(directory: output.deletingLastPathComponent()) }

  func observeMenuBar() {
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(menuBarChanged),
      name: MenuBar.changed, object: menuBar.directory.path)
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(checkFromMenu),
      name: MenuBar.requested, object: menuBar.directory.path)
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(openFromMenu),
      name: MenuBar.opened, object: menuBar.directory.path)
  }

  @objc func menuBarChanged() {
    guard let menuCheck, !menuBar.enabled, !menuCheck.isCancelled else { return }
    menuCheck.cancel(waitForExit: false)
  }

  @objc private func openFromMenu() {
    guard menuBar.enabled, !terminating, !installingAppUpdate, !operation.hasRequest else { return }
    openUpdatesOnLoad = (menuBar.read().count ?? 0) > 0
    refreshChangedInstallation()
    showRequestedUpdates()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    refreshChangedInstallation()
  }

  // A new local installation needs fresh package identities. Collect them only in the visible app.
  private func refreshChangedInstallation() {
    guard menuInventoryChanged, !terminating, canStartStandaloneTask, !operation.hasQueuedUpdates else { return }
    refreshInventory(reusingRecent: true)
  }

  func showRequestedUpdates() {
    guard openUpdatesOnLoad, hasDisplayedData, refreshState != .refreshing else { return }
    openUpdatesOnLoad = false
    if !operation.hasRequest && !terminating && !installingAppUpdate {
      web.evaluateJavaScript("window.showPackageUpdates()", completionHandler: nil)
    }
  }

  @objc private func checkFromMenu() {
    let menu = menuBar
    guard menu.consumeRequest() else { return }
    guard canStartStandaloneTask, !operation.hasQueuedUpdates, !terminating,
      security.inventory == nil, !webRecovery.isRecovering else {
      menu.notify()
      return
    }
    guard let brew = try? Inventory.locateBrew() else { menu.markFailed(); return }
    let inventory = Inventory(brew: brew)
    menuCheck = inventory
    sendRefreshState()
    DispatchQueue.global(qos: .utility).async { [output] in
      let check: PackageCheck?
      do {
        check = try inventory.checkForMenu(at: output, windowIsActive: {
          // The user may have opened the window while Homebrew was running.
          DispatchQueue.main.sync { NSApp.isActive || self.openUpdatesOnLoad }
        })
      } catch is HomebrewOperationLock.Failure {
        check = nil
      } catch {
        if !inventory.isCancelled { menu.markFailed() }
        check = nil
      }
      DispatchQueue.main.async { self.finishMenuCheck(inventory, result: check) }
    }
  }

  func finishMenuCheck(_ inventory: Inventory, result: PackageCheck?) {
    guard !terminating, menuCheck === inventory else { return }
    menuCheck = nil
    sendRefreshState()
    menuBar.notify()

    let succeeded = result != nil && result?.failedAt == nil
    if succeeded { menuInventoryChanged = result?.snapshotID == nil }
    if webRecovery.isRecovering {
      reloadTerminatedWebContentIfReady()
    } else if menuInventoryChanged && (NSApp.isActive || openUpdatesOnLoad) {
      refreshChangedInstallation()
    } else if succeeded && !menuInventoryChanged {
      loadReport()
    } else {
      // An unchanged check does not reload the page. Finish any work deferred by its last delivery.
      showRequestedUpdates()
      if hasDisplayedData { restorePendingRemoval() }
      runPendingSecurityScan()
    }
  }

  func startMenuBarIfEnabled() {
    guard menuBar.enabled, !terminating, !installingAppUpdate else { return }
    menuLifetime.start { [weak self] error in
      guard let self, !self.terminating else { return }
      self.showError(error.localizedDescription)
    }
  }

  @objc func toggleMenuBar() {
    guard !installingAppUpdate, !auxiliaryBusy else { return }
    do {
      if menuBar.enabled {
        try loginItem.disableMenu(menuBar)
        menuBarChanged()
        // A quick re-enable must wait for the old instance to exit before opening its replacement.
        guard !menuLifetime.stopping else { return }
        menuLifetime.suspend { [weak self] stopped in
          guard let self, !self.terminating else { return }
          self.syncAppUpdateControls()
          self.reloadTerminatedWebContentIfReady()
          if self.menuBar.enabled { self.startMenuBarIfEnabled() }
          else if !stopped { self.showError(self.helperStopError) }
        }
        syncAppUpdateControls()
      } else {
        try menuBar.setEnabled(true)
        startMenuBarIfEnabled()
      }
    } catch { showError(error.localizedDescription) }
  }

  @objc func toggleLogin() {
    guard menuBar.enabled, !installingAppUpdate, !auxiliaryBusy else { return }
    do {
      let enable = loginItem.status() != .enabled
      try loginItem.set(enable)
      if !enable {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.startMenuBarIfEnabled() }
      }
    } catch { showError(error.localizedDescription) }
  }

  var helperStopError: String {
    NSLocalizedString("Could not quit the menu bar helper. Please try again.", comment: "")
  }
}
