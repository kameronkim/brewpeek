import Cocoa

enum TerminationDecision {
  case allow
  case confirmQueueDiscard
  case offerQuit(UpdateQuit, requestID: String)
  case block(String)

  static func resolve(operation: PackageOperationCoordinator) -> Self {
    let hasQueue = operation.hasQueuedUpdates
    if let update = operation.updateQuit, let id = operation.requestID {
      if hasQueue {
        return .block("Wait for Homebrew to finish verifying updates. Any remaining requests will still need your approval.")
      }
      if update.isReopening { return .block("Waiting for the updated apps to reopen.") }
      return .offerQuit(update, requestID: id)
    }

    if hasQueue && !operation.hasRequest { return .confirmQueueDiscard }
    if operation.phase == .discarding {
      return .block("Wait for BrewPeek to finish discarding the saved cleanup task.")
    }
    if operation.isExecuting {
      return .block("Keep BrewPeek open until Homebrew finishes. Closing now could interrupt the package operation.")
    }
    // A queued review owns the selection even before its plan arrives.
    if operation.hasPlan || hasQueue {
      return .block("Wait for the current operation to finish or cancel the package confirmation before closing BrewPeek.")
    }
    return .allow
  }
}

extension DesktopApp {
  private func permitClose() -> Bool {
    guard !menuLifetime.stopping else { return false }
    switch TerminationDecision.resolve(operation: operation) {
    case .allow:
      return true
    case .block(let message):
      sendUpdate(["kind": "closeBlocked", "message": message])
      return false
    case .offerQuit(let update, let id):
      sendUpdate(update.prompt(requestID: id, preferences: preferences))
      return false
    case .confirmQueueDiscard:
      let alert = NSAlert()
      alert.messageText = NSLocalizedString("Quit and clear queued updates?", comment: "")
      alert.informativeText = NSLocalizedString("Queued updates will not run.", comment: "")
      alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
      alert.addButton(withTitle: NSLocalizedString("Quit BrewPeek", comment: ""))
      guard alert.runModal() == .alertSecondButtonReturn else { return false }
      // Closing the last window can also send applicationShouldTerminate.
      return operation.discardQueueForQuit()
    }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    // Keep the installer owner alive until Sparkle cancels or requests the actual relaunch.
    !installingAppUpdate && permitClose()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard permitClose() else { return .terminateCancel }
    if !closingLastWindow { menuBar.clearLoginRecovery() }
    guard !terminating, !closingLastWindow, menuLifetime.running else { return .terminateNow }
    menuLifetime.suspend { stopped in
      DispatchQueue.main.async {
        if !stopped { self.showError(self.helperStopError) }
        sender.reply(toApplicationShouldTerminate: stopped)
      }
    }
    return .terminateLater
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    closingLastWindow = true
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    saveWindowFrame()
    terminating = true
    if let menuCheck {
      menuCheck.cancel()
      menuBar.notify()
    }
    if !closingLastWindow { menuLifetime.stop() }
    security.reset()
    inventoryRefresh.cancel()
    security.waitForCommands()
    operation.control?.cancelAndWait()
  }
}
