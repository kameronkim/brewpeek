import Cocoa
import WebKit

struct AppUpdateControls: Equatable {
  var release: AppRelease?
  var offerID: String?
  var canInstall: Bool
  var installing: Bool
}

extension DesktopApp {
  var homebrewBlocksAppUpdate: Bool {
    auxiliaryBusy || operation.phase != .idle || operation.hasPlan || operation.requestID != nil ||
      webRecovery.isRecovering || webRecovery.isRestoring || !openingApps.isEmpty
  }

  var appUpdateControls: AppUpdateControls {
    let release = appUpdates.release
    let offerID = release?.downloadable == true && sparkle.installationConfigured ? appUpdates.offerID : nil
    let allowed = offerID != nil && !homebrewBlocksAppUpdate &&
      !appUpdates.checking && !installingAppUpdate && !terminating
    return AppUpdateControls(release: release, offerID: offerID, canInstall: allowed, installing: installingAppUpdate)
  }

  func syncAppUpdateControls(force: Bool = false) {
    guard pageReady || appInstallButton != nil else { return }
    let state = appUpdateControls
    if let button = appInstallButton {
      button.isEnabled = state.canInstall && button.identifier?.rawValue == state.offerID
    }
    guard pageReady, force || lastAppUpdateControls != state else { return }
    lastAppUpdateControls = state
    web.callAsyncJavaScript("window.setAppUpdateVersion(version, offerID, enabled, installing, currentVersion)",
      arguments: ["currentVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        "version": state.release?.version as Any? ?? NSNull(),
        "offerID": state.offerID as Any? ?? NSNull(),
        "enabled": state.canInstall, "installing": state.installing], in: nil, in: .page) { _ in }
  }

  @objc func checkForAppUpdates() { checkAppVersion(manual: true) }

  func checkAppVersion(manual: Bool, notifyIfPending: Bool = false) {
    guard !installingAppUpdate else { return }
    appUpdates.check(manual: manual) { [weak self] result, notify in
      guard let self, !self.terminating else { return }
      self.syncAppUpdateControls()
      guard notify || (notifyIfPending && result == .pendingUpdate) else { return }
      let alert = NSAlert()
      switch result {
      case .available(let release):
        alert.messageText = String(format: NSLocalizedString("BrewPeek %@ is available.", comment: ""), release.version)
        if let offerID = self.appUpdateControls.offerID {
          let button = alert.addButton(withTitle: NSLocalizedString("Update", comment: ""))
          button.identifier = NSUserInterfaceItemIdentifier(offerID)
          self.appInstallButton = button
          button.isEnabled = self.appUpdateControls.canInstall
          alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
          alert.beginSheetModal(for: self.window) { response in
            self.appInstallButton = nil
            if response == .alertFirstButtonReturn { self.installAppUpdate(offerID: offerID) }
          }
          return
        }
      case .current:
        alert.messageText = NSLocalizedString("No newer version of BrewPeek is available for this Mac.", comment: "")
      case .pendingUpdate:
        alert.messageText = NSLocalizedString("A previous BrewPeek update is pending.", comment: "")
        alert.informativeText = NSLocalizedString("Finish or cancel the previous update, then check the current feed again.", comment: "")
        alert.addButton(withTitle: NSLocalizedString("Check Again", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.beginSheetModal(for: self.window) { response in
          if response == .alertFirstButtonReturn { self.checkForAppUpdates() }
        }
        return
      case .unavailable:
        alert.messageText = NSLocalizedString("Couldn’t check for BrewPeek updates. Try again later.", comment: "")
      }
      alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
      alert.beginSheetModal(for: self.window)
    }
    syncAppUpdateControls()
  }

  func installAppUpdate(offerID: String) {
    let state = appUpdateControls
    guard state.canInstall, let release = state.release, state.offerID == offerID, let key = appUpdates.offerKey else { return }
    prepareForAppUpdate { [weak self] in
      guard let self else { return }
      guard self.appUpdateControls.offerID == offerID, !self.homebrewBlocksAppUpdate else {
        self.finishAppUpdate(offerAction: .keep)
        return
      }
      self.startAppInstallation(release, key: key)
    }
  }

  func prepareForAppUpdate(_ start: @escaping () -> Void) {
    installingAppUpdate = true
    security.pauseForRefresh()
    securityCommands.notify(queue: .main) { [weak self] in
      guard let self, self.installingAppUpdate, !self.terminating else { return }
      start()
    }
  }

  private func startAppInstallation(_ release: AppRelease, key: String) {
    do {
      try sparkle.install(release, offerKey: key) { [weak self] action in
        self?.finishAppUpdate(offerAction: action)
      }
    } catch {
      finishAppUpdate(offerAction: .keep)
      let alert = NSAlert(error: error)
      alert.beginSheetModal(for: window)
    }
  }

  func finishAppUpdate(offerAction: AppInstallOfferAction) {
    if offerAction != .keep { appUpdates.invalidateOffer() }
    installingAppUpdate = false
    guard !terminating else { return }
    runPendingSecurityScan()
    if offerAction == .recheck { checkAppVersion(manual: false, notifyIfPending: true) }
    if webRecovery.isRecovering { reloadTerminatedWebContentIfReady() }
    else if pageReady { restorePendingRemoval() }
  }
}
