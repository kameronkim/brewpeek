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
    backgroundWorkInProgress || operation.hasRequest || operation.hasQueuedUpdates ||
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
    security.pause { [weak self] in
      guard let self, self.installingAppUpdate, !self.terminating else { return }
      self.menuLifetime.suspend { stopped in
        guard self.installingAppUpdate, !self.terminating else { return }
        guard stopped else {
          self.finishAppUpdate(offerAction: .keep)
          self.showError(self.helperStopError)
          return
        }
        start()
      }
    }
  }

  private func startAppInstallation(_ release: AppRelease, key: String) {
    sparkle.driver.beforeRelaunch = { [weak self] resume in
      guard let self else { resume(); return }
      self.captureViewForRelaunch(build: release.build, resume: resume)
    }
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
    sparkle.driver.beforeRelaunch = nil
    if offerAction != .keep { appUpdates.invalidateOffer() }
    installingAppUpdate = false
    guard !terminating else { return }
    menuLifetime.resume()
    startMenuBarIfEnabled()
    preferences.removeObject(forKey: Self.relaunchKey)
    runPendingSecurityScan()
    if offerAction == .recheck { checkAppVersion(manual: false, notifyIfPending: true) }
    if webRecovery.isRecovering { reloadTerminatedWebContentIfReady() }
    else if pageReady { restorePendingRemoval() }
  }
}

extension DesktopApp {
  private static let relaunchKey = "appUpdate.relaunchView"

  // Let native saves finish before starting the WebKit timeout.
  func captureViewForRelaunch(build: String, resume: @escaping () -> Void) {
    if let notesBridge {
      notesBridge.afterPendingWrites { [weak self] in
        guard let self else { resume(); return }
        self.readRelaunchView(build: build, resume: resume)
      }
    } else {
      readRelaunchView(build: build, resume: resume)
    }
  }

  private func readRelaunchView(build: String, resume: @escaping () -> Void) {
    var finished = false
    let finish: (Record?) -> Void = { [weak self] view in
      guard !finished else { return }
      finished = true
      defer { resume() }
      guard let self, self.installingAppUpdate else { return }
      let snapshot: Record
      if let view, PropertyListSerialization.propertyList(view, isValidFor: .binary) {
        snapshot = view
      } else if let backup = self.notesBridge?.relaunchBackup, !backup.drafts.isEmpty {
        snapshot = ["drafts": backup.drafts, "scope": backup.scope]
      } else { return }
      self.preferences.set(["build": build, "saved": Date(), "view": snapshot], forKey: Self.relaunchKey)
    }
    guard pageReady, hasDisplayedData, !webRecovery.isRecovering else { finish(nil); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish(nil) }
    web.callAsyncJavaScript("return await window.captureRelaunchView()", arguments: [:], in: nil, in: .page) {
      finish((try? $0.get()) as? Record)
    }
  }

  func takeRelaunchView(build: String?) -> Record? {
    guard let entry = preferences.dictionary(forKey: Self.relaunchKey) else { return nil }
    preferences.removeObject(forKey: Self.relaunchKey)
    guard let build, entry["build"] as? String == build,
      let saved = entry["saved"] as? Date, (0..<300).contains(Date().timeIntervalSince(saved)) else { return nil }
    return entry["view"] as? Record
  }
}
