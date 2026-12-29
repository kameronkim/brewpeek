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
    guard menuBar.enabled, availability.canShowUpdates else { return }
    openUpdatesOnLoad = (menuBar.read().count ?? 0) > 0
    refreshChangedInstallation()
    showRequestedUpdates()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    refreshChangedInstallation()
  }

  // A new local installation needs fresh package identities. Collect them only in the visible app.
  private func refreshChangedInstallation() {
    guard menuInventoryChanged, availability.canRefreshFromMenu else { return }
    refreshInventory(reusingRecent: true)
  }

  func showRequestedUpdates() {
    guard openUpdatesOnLoad, hasDisplayedData, availability.refreshState != .refreshing else { return }
    openUpdatesOnLoad = false
    if availability.canShowUpdates {
      web.evaluateJavaScript("window.showPackageUpdates()", completionHandler: nil)
    }
  }

  @objc private func checkFromMenu() {
    let menu = menuBar
    guard menu.consumeRequest() else { return }
    guard availability.canRefreshFromMenu,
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
      // An unchanged check only needs to advance the displayed time.
      if result == nil, pageReady {
        let saved = menuBar.read()
        if let id = saved.snapshotID, let date = saved.checkedAt {
          web.callAsyncJavaScript("window.setPackageCheckTime(id, time)",
            arguments: ["id": id, "time": ISO8601DateFormatter().string(from: date)],
            in: nil, in: .page, completionHandler: nil)
        }
      }
      showRequestedUpdates()
      if hasDisplayedData { restorePendingRemoval() }
      runPendingSecurityScan()
    }
  }

  func configureMenuBarOnFirstLaunch() {
    do {
      guard menuLifetime.bundle != nil, try loginItem.prepareFirstLaunch(menuBar) else { return }
    } catch {
      showError(error.localizedDescription)
      return
    }

    let alert = NSAlert()
    alert.messageText = NSLocalizedString("Launch BrewPeek at login?", comment: "")
    alert.informativeText = NSLocalizedString(
      "BrewPeek stays in the menu bar when you close the window and checks for package updates every 12 hours. You can change these settings in the BrewPeek menu.",
      comment: "")
    alert.addButton(withTitle: NSLocalizedString("Launch at Login", comment: ""))
    alert.addButton(withTitle: NSLocalizedString("Not Now", comment: "")).keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn, let self, !self.terminating,
        self.menuBar.enabled, self.availability.canChangeMenuSettings else { return }
      do { try self.loginItem.set(true) }
      catch { self.showError(error.localizedDescription) }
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
    guard availability.canChangeMenuSettings else { return }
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
    guard menuBar.enabled, availability.canChangeMenuSettings else { return }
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
