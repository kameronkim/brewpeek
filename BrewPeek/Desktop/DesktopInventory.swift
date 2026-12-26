import Cocoa
import WebKit

extension DesktopApp {
  @objc func refresh() {
    refreshInventory(reusingRecent: false)
  }

  func refreshInventory(reusingRecent: Bool) {
    guard canStartStandaloneTask else { return }
    if appUpdates.retryOnRefresh { checkAppVersion(manual: false) }
    inventoryRefresh.refresh(output: output, security: security, reusingRecent: reusingRecent,
      onStart: showRefreshProgress) { [weak self] result in
      self?.finishRefresh(result)
    }
  }

  private func showRefreshProgress() {
    recoveryChecked = false
    syncAppUpdateControls()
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
  }

  func finishRefresh(_ result: Result<Record, Error>) {
    let error: Error?
    switch result {
    case .success(let snapshot):
      // Reconcile validated IDs even while WebKit reloads.
      operation.reconcileQueue(with: snapshot)
      error = nil
    case .failure(let failure):
      error = failure
    }

    syncAppUpdateControls()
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
      arguments: ["state": menuCheck == nil ? inventoryRefresh.state.rawValue : "refreshing"], in: nil, in: .page
    ) { _ in }
  }

  func loadReport() {
    guard pageReady else { return }
    inventoryRefresh.load(output: output) { [weak self] requestID, result in
      guard let self, self.pageReady else { return }
      switch result {
      case .success(let snapshot):
        guard let snapshot else {
          if self.inventoryRefresh.state != .refreshing { self.showLoadingFailure() }
          return
        }
        self.security.observe(snapshot)
        self.web.isHidden = false
        self.web.callAsyncJavaScript(
          """
          window.setInventory(snapshot, { relaunchView, queue, cached: refreshState !== 'idle' });
          window.setRefreshState(refreshState);
          return true;
          """,
          arguments: ["snapshot": snapshot, "queue": self.operation.queue.record, "refreshState": self.inventoryRefresh.state.rawValue,
            "relaunchView": self.relaunchView as Any? ?? NSNull()], in: nil,
          in: .page
        ) { [weak self] result in
          guard let self, self.inventoryRefresh.loadID == requestID, self.pageReady else { return }
          if case .failure(let error) = result {
            self.showLoadingFailure()
            self.showError(error.localizedDescription)
          } else {
            self.relaunchView = nil
            self.loadingSpinner.stopAnimation(nil)
            self.loading.isHidden = true
            self.web.isHidden = false
            // AppKit skips the hidden web view when the window first opens.
            if !self.hasDisplayedData, let window = self.web.window,
              window.firstResponder == nil || window.firstResponder === window {
              window.makeFirstResponder(self.web)
            }
            self.hasDisplayedData = true
            self.restoreWebOperationState()
            if self.openUpdatesOnLoad && self.inventoryRefresh.state != .refreshing {
              self.openUpdatesOnLoad = false
              if !self.operation.hasRequest {
                self.web.evaluateJavaScript("window.showPackageUpdates()", completionHandler: nil)
              }
            }
            self.restorePendingRemoval()
            self.startSecurityRefresh(snapshot)
          }
        }
      case .failure(let error):
        // A corrupt saved snapshot must not interrupt the fresh collection.
        if self.inventoryRefresh.state == .refreshing { return }
        self.showLoadingFailure()
        self.showError(error.localizedDescription)
      }
    }
  }

  func showLoadingFailure(useSavedData: Bool = false) {
    if webRecovery.isRecovering {
      // The native worker still owns its request until it finishes.
      guard !backgroundWorkInProgress, operation.phase == .idle else { return }
      inventoryRefresh.invalidateLoad()
      webRecovery.finishRecovery()
      operation.dismissPendingRequest()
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
