import Cocoa
import WebKit

struct AppUpdateControls: Equatable {
  var release: AppRelease?
  var offeredBuild: String?
  var canInstall: Bool
  var installing: Bool
}

extension DesktopApp {
  var homebrewBlocksAppUpdate: Bool {
    auxiliaryBusy || operation.phase != .idle || operation.hasPlan || operation.requestID != nil ||
      webRecovery.isRecovering || webRecovery.isRestoring || !openingApps.isEmpty || securityInventory != nil
  }

  var appUpdateControls: AppUpdateControls {
    let release = appUpdates.release
    let offeredBuild = release?.downloadable == true && sparkle.installationConfigured ? release?.build : nil
    let allowed = offeredBuild != nil && !homebrewBlocksAppUpdate &&
      !appUpdates.checking && !installingAppUpdate && !terminating
    return AppUpdateControls(release: release, offeredBuild: offeredBuild, canInstall: allowed, installing: installingAppUpdate)
  }

  func syncAppUpdateControls(force: Bool = false) {
    guard pageReady || appInstallButton != nil else { return }
    let state = appUpdateControls
    appInstallButton?.isEnabled = state.canInstall
    guard pageReady, force || lastAppUpdateControls != state else { return }
    lastAppUpdateControls = state
    web.callAsyncJavaScript("window.setAppUpdateVersion(version, build, enabled, installing)",
      arguments: ["version": state.release?.version as Any? ?? NSNull(),
        "build": state.offeredBuild as Any? ?? NSNull(),
        "enabled": state.canInstall, "installing": state.installing], in: nil, in: .page) { _ in }
  }

  @objc func checkForAppUpdates() { checkAppVersion(manual: true) }

  func checkAppVersion(manual: Bool) {
    guard !installingAppUpdate else { return }
    appUpdates.check(manual: manual) { [weak self] result, notify in
      guard let self, !self.terminating else { return }
      self.syncAppUpdateControls()
      guard notify else { return }
      let alert = NSAlert()
      switch result {
      case .available(let release):
        alert.messageText = String(format: NSLocalizedString("BrewPeek %@ is available.", comment: ""), release.version)
        if self.appUpdateControls.offeredBuild != nil {
          let button = alert.addButton(withTitle: NSLocalizedString("Update", comment: ""))
          self.appInstallButton = button
          button.isEnabled = self.appUpdateControls.canInstall
          alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
          alert.beginSheetModal(for: self.window) { response in
            self.appInstallButton = nil
            if response == .alertFirstButtonReturn { self.installAppUpdate(build: release.build) }
          }
          return
        }
      case .current:
        alert.messageText = NSLocalizedString("No newer version of BrewPeek is available for this Mac.", comment: "")
      case .unavailable:
        alert.messageText = NSLocalizedString("Couldn’t check for BrewPeek updates. Try again later.", comment: "")
      }
      alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
      alert.beginSheetModal(for: self.window)
    }
    syncAppUpdateControls()
  }

  func installAppUpdate(build: String) {
    let state = appUpdateControls
    guard state.canInstall, let release = state.release, release.build == build else { return }
    installingAppUpdate = true
    do {
      try sparkle.install(release) { [weak self] action in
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
    if offerAction == .recheck { checkAppVersion(manual: false) }
    if webRecovery.isRecovering { reloadTerminatedWebContentIfReady() }
    else if pageReady { loadReport() }
  }
}
