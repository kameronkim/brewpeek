import AppKit
import MenuBarKit

extension DesktopApp {
  var menuBar: MenuBar { menuChecks.menu }

  func observeMenuBar() {
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(menuBarChanged),
      name: MenuBar.changed, object: menuBar.directory.path)
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(checkFromMenu),
      name: MenuBar.requested, object: menuBar.directory.path)
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(openFromMenu),
      name: MenuBar.opened, object: menuBar.directory.path)
  }

  @objc func menuBarChanged() {
    menuChecks.cancelIfDisabled()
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
    guard menuChecks.needsInventory, availability.canRefreshFromMenu else { return }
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
    let available = availability.canRefreshFromMenu && security.inventory == nil && !webRecovery.isRecovering
    menuChecks.request(available: available, windowIsActive: { [weak self] in
      NSApp.isActive || self?.openUpdatesOnLoad == true
    }, started: { [weak self] in
      self?.syncAppUpdateControls()
      self?.sendRefreshState()
    }, completed: { [weak self] outcome in
      self?.finishMenuCheck(outcome)
    })
  }

  func finishMenuCheck(_ outcome: MenuCheckCoordinator.Outcome) {
    guard !terminating else { return }
    syncAppUpdateControls()
    sendRefreshState()
    if webRecovery.isRecovering {
      reloadTerminatedWebContentIfReady()
    } else if menuChecks.needsInventory && (NSApp.isActive || openUpdatesOnLoad) {
      refreshChangedInstallation()
    } else if case .reload = outcome {
      loadReport()
    } else {
      // An unchanged check only needs to advance the displayed time.
      if case .unchanged(let time?) = outcome, pageReady {
        web.callAsyncJavaScript("window.setPackageCheckTime(id, time)",
          arguments: ["id": time.snapshotID, "time": time.timestamp],
          in: nil, in: .page, completionHandler: nil)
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
