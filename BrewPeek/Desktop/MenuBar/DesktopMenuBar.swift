import AppKit
import MenuBarKit

extension DesktopApp {
  var menuBar: MenuBar { MenuBar(directory: output.deletingLastPathComponent()) }

  func observeMenuBar() {
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(checkFromMenu),
      name: MenuBar.requested, object: menuBar.directory.path)
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(openUpdatesFromMenu),
      name: MenuBar.openUpdates, object: menuBar.directory.path)
  }

  @objc private func openUpdatesFromMenu() {
    guard menuBar.enabled, !terminating, !installingAppUpdate, !operation.hasRequest else { return }
    if hasDisplayedData && canUseCurrentInventory {
      web.evaluateJavaScript("window.showPackageUpdates()", completionHandler: nil)
    } else if !hasDisplayedData || inventoryRefresh.state == .refreshing {
      openUpdatesOnLoad = true
    }
  }

  @objc private func checkFromMenu() {
    let menu = menuBar
    guard menu.consumeRequest() else { return }
    guard canStartStandaloneTask, !operation.hasQueuedUpdates, !terminating,
      security.inventory == nil, inventoryRefresh.state == .idle else {
      menu.notify()
      return
    }
    guard let brew = try? Inventory.locateBrew() else { menu.markFailed(); return }
    let inventory = Inventory(brew: brew)
    menuCheck = inventory
    sendRefreshState()
    DispatchQueue.global(qos: .utility).async { [output] in
      let applied: Bool
      do {
        if let result = try inventory.checkForMenu(at: output), let updates = inventory.reusableUpdates(result) {
          applied = try InventoryStore.applyMenuUpdates(updates, to: output)
        } else { applied = false }
      } catch is HomebrewOperationLock.Failure {
        applied = false
      } catch {
        if !inventory.isCancelled { menu.markFailed() }
        applied = false
      }
      DispatchQueue.main.async {
        guard !self.terminating, self.menuCheck === inventory else { return }
        self.menuCheck = nil
        self.sendRefreshState()
        if applied { self.loadReport() }
        menu.notify()
      }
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
        menuLifetime.stop()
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
