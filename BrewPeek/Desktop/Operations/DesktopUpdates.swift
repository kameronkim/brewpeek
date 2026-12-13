import Cocoa
import WebKit

extension DesktopApp {
  func sendUpdate(_ event: Record) {
    if let snapshot = event["snapshot"] as? Record { observeSecuritySnapshot(snapshot) }
    webRecovery.remember(event)
    if webRecovery.isRecovering {
      reloadTerminatedWebContentIfReady()
      return
    }
    guard pageReady else {
      if let snapshot = event["snapshot"] as? Record { startSecurityRefresh(snapshot) }
      return
    }
    web.callAsyncJavaScript(
      "window.receiveUpdate(event)", arguments: ["event": event], in: nil, in: .page
    ) { result in
      if case .failure(let error) = result {
        NSLog("Update UI delivery failed: %@", error.localizedDescription)
      }
      if let snapshot = event["snapshot"] as? Record { self.startSecurityRefresh(snapshot) }
    }
  }
  func handleUpdate(_ body: Any) {
    guard let request = body as? Record, let action = request["action"] as? String else { return }
    if action == "installAppUpdate" {
      if let offerID = request["offerID"] as? String { installAppUpdate(offerID: offerID) }
      return
    }
    guard !installingAppUpdate else { return }
    if action == "dismissResults" {
      guard !busy, !operation.hasPlan else { return }
      webRecovery.lastResult = nil
      return
    }
    if action == "cancel" {
      guard let id = request["requestID"] as? String, !id.isEmpty else { return }
      if !operation.hasRequest, webRecovery.pendingEvent?["requestID"] as? String == id {
        // An error can finish the worker while the page is waiting for cancellation.
        sendUpdate(["kind": "cancelled", "requestID": id])
      } else {
        operation.cancel(requestID: id, allowDismissal: !busy)
      }
      return
    }
    if action == "scheduleQuit" || action == "cancelScheduledQuit" {
      setUpdateQuit(action: action, request: request)
      return
    }
    if action == "prepareDiscardCleanup" {
      guard let requestID = request["requestID"] as? String else { return }
      guard !busy, !operation.hasPlan, inventoryRefreshState == "idle",
        let id = request["recoveryID"] as? String, webRecovery.lastResult?["recoveryID"] as? String == id,
        operation.beginPreparation(requestID: requestID, operation: "cleanup-discard") != nil
      else {
        sendUpdate(["kind": "cancelled", "requestID": requestID])
        return
      }
      operation.publishPlan(.discard(id: id, token: UUID().uuidString), requestID: requestID)
      return
    }
    guard !busy else { return }

    if ["prepare", "prepareUninstall", "prepareVersions"].contains(action),
      let keys = request["keys"] as? [String] { webRecovery.keys = keys }
    let approved = operation.approvedPlan(token: request["token"] as? String)
    switch action {
    case "reopenUpdatedApp":
      guard !operation.hasPlan, let token = request["token"] as? String,
        let resultID = request["resultID"] as? String else { return }
      reopenUpdatedApp(token: token, resultID: resultID)
    case "quitUpdateApps":
      requestAppQuit(request, runningApps: matchingRunningApps)
    case "startTrust":
      guard case let .trust(plan)? = approved else { return }
      startUpdateTrust(plan, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "prepareVersions":
      guard let keys = request["keys"] as? [String], keys.count == 1 else { return }
      prepareVersionCleanup(
        key: keys[0], requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "startVersions":
      guard case let .versions(plan)? = approved, let selected = request["versions"] as? [String] else { return }
      startVersionCleanup(
        plan, selected: selected, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "prepareCleanup":
      guard let id = request["recoveryID"] as? String else { return }
      prepareSavedCleanup(id: id, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "startCleanup":
      guard case let .cleanup(plan)? = approved else { return }
      startSavedCleanup(plan, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "discardCleanup":
      guard case let .discard(id, _)? = approved else { return }
      discardSavedCleanup(id: id, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "prepareUninstall":
      guard let keys = request["keys"] as? [String], keys.count == 1 else { return }
      preparePackageRemoval(
        key: keys[0], requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "startUninstall":
      guard case let .uninstall(plan)? = approved else { return }
      startPackageRemoval(plan, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "prepare":
      guard let keys = request["keys"] as? [String], !keys.isEmpty else { return }
      operation.clearQuitRequests()
      prepareUpdate(keys: keys, requestID: request["requestID"] as? String ?? UUID().uuidString)
    case "start":
      guard case let .update(plan)? = approved else { return }
      startUpdate(plan, requestID: request["requestID"] as? String ?? UUID().uuidString)
    default:
      break
    }
  }

  func prepareUpdate(keys: [String], requestID: String, brew: String? = nil) {
    operation.preparePlan(requestID: requestID, operation: "update") { control, _ in
      .update(try Upgrade(brew: brew ?? Inventory.locateBrew()).prepare(keys: keys, control: control))
    }
  }

  private func startUpdate(_ plan: UpgradePlan, requestID: String) {
    let active = matchingRunningApps(for: plan.packages)
    guard active.isEmpty else {
      reportRunningUpdateApps(active, plan: plan, requestID: requestID)
      return
    }
    guard let control = operation.beginPreparation(
      requestID: requestID, rechecking: true, operation: "update", message: "Rechecking the confirmed plan…") else { return }
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let engine = Upgrade(brew: try Inventory.locateBrew())
        try HomebrewOperationLock.withLock(at: destination) {
          let fresh = try engine.prepare(keys: plan.selected.map(\.id), control: control)
          var closedApps: Set<QuitCaskApp>?
          let allowed = self.authorizeMutation {
            guard self.operation.acceptRecheckedPlan(
              .update(fresh), unchanged: fresh.fingerprint == plan.fingerprint,
              requestID: requestID
            ) else { return false }
            closedApps = self.beginPreparedUpdate(fresh, requestID: requestID)
            return closedApps != nil
          }
          guard allowed, let closedApps else { return }
          var result = try engine.execute(fresh, quitApps: closedApps) { event in
            var event = event
            event["requestID"] = requestID
            DispatchQueue.main.async { self.sendUpdate(event) }
          }
          // Keep results even if inventory collection fails after an otherwise completed upgrade.
          self.refreshInventoryAfterOperation(requestID: requestID,
            to: &result, inventory: engine.homebrew.inventory, destination: destination,
            invalidatingSizes: Set((result["packages"] as? [Record] ?? []).compactMap { $0["id"] as? String }), installedInfo: engine.homebrew.latestInstalledInfo)
          result["retryKeys"] = fresh.selected.map(\.id)
          result["command"] = try UpgradeTrust.commands(fresh.selected, preview: false).map { batch in
            ([engine.homebrew.inventory.brew] + batch.arguments).map {
              "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }.joined(separator: " ")
          }.joined(separator: " && ")
          let completed = result
          DispatchQueue.main.async {
            self.finishUpdate(completed, requestID: requestID)
          }
        }
      } catch {
        DispatchQueue.main.async {
          if let required = error as? UpgradeTrustRequired {
            self.operation.publishPlan(.trust(required.plan), requestID: requestID)
            return
          }
          guard self.finishPackageOperation([
            "kind": "error", "message": error.localizedDescription,
          ], requestID: requestID) else { return }
        }
      }
    }
  }

  /// Only processes that actually exited before the upgrade can be offered again.
  private func beginPreparedUpdate(_ plan: UpgradePlan, requestID: String) -> Set<QuitCaskApp>? {
    let active = matchingRunningApps(for: plan.packages)
    guard active.isEmpty else {
      guard operation.finishPreparation(requestID) else { return nil }
      reportRunningUpdateApps(active, plan: plan, requestID: requestID)
      return nil
    }
    let updatedIDs = Set(plan.packages.map(\.id))
    let closedApps = Set(operation.quitRequests.compactMap { app, target in
      app.isTerminated && updatedIDs.contains(target.packageID) ? target : nil
    })
    guard beginPackageExecution(record: plan.record, requestID: requestID,
      update: UpdateQuit(closedApps: closedApps)) else { return nil }
    return closedApps
  }

  typealias RunningCask = (app: NSRunningApplication, packageID: String, path: String)

  func requestAppQuit(_ request: Record, runningApps: ([UpgradePackage]) -> [RunningCask]) {
    guard let requestID = request["requestID"] as? String,
      case let .update(plan)? = operation.approvedPlan(token: request["token"] as? String),
      let prompt = operation.takeQuitPrompt(requestID: requestID, token: request["quitToken"] as? String)
    else { return }
    let active = runningApps(plan.packages)
    // NSRunningApplication equality distinguishes relaunches even if a PID or path is reused.
    if !active.isEmpty, Set(active.map(\.app)) != prompt.apps {
      reportRunningUpdateApps(active, plan: plan, requestID: requestID, changed: true)
      return
    }
    var manual: [RunningCask] = []
    for target in active {
      let (app, packageID, path) = target
      let bundleID = app.bundleIdentifier
      if app.processIdentifier == ProcessInfo.processInfo.processIdentifier || !app.terminate() {
        manual.append(target)
      } else if let bundleID {
        operation.recordQuit(app, target: QuitCaskApp(packageID: packageID, path: path, bundleID: bundleID))
      }
    }
    // A successful terminate() only confirms that the request was sent.
    sendUpdate([
      "kind": "appQuitRequested", "requestID": requestID, "retryUpdateToken": plan.token,
      "quitStatus": active.isEmpty ? "closed" : manual.isEmpty ? "requested" : "manual",
      "runningApps": runningAppNames(manual),
    ])
  }

  /// Retain the approved plan so Retry rechecks it instead of requesting approval again.
  private func reportRunningUpdateApps(
    _ apps: [RunningCask], plan: UpgradePlan, requestID: String, changed: Bool = false
  ) {
    let names = runningAppNames(apps)
    let prompt = operation.awaitAppQuit(plan, requestID: requestID, apps: Set(apps.map(\.app)))
    sendUpdate([
      "quitToken": prompt.token, "runningAppsChanged": changed, "runningAppCount": prompt.apps.count,
      "kind": "error", "runningApps": names, "retryUpdateToken": plan.token,
      "message": "Close these apps before updating, then retry: " + names.joined(separator: ", "),
      "requestID": requestID,
    ])
  }

  private func matchingRunningApps(for packages: [UpgradePackage]) -> [RunningCask] {
    let targets = packages.filter { $0.type == "cask" }.flatMap { package in
      package.apps.compactMap { path in
        CaskApps.AppIdentity(path: path).map { (id: package.id, path: path, identity: $0) }
      }
    }
    guard !targets.isEmpty else { return [] }
    return NSWorkspace.shared.runningApplications.compactMap { app in
      guard let url = app.bundleURL, let running = CaskApps.AppIdentity(url),
        let target = targets.first(where: { $0.identity.matches(running) }) else { return nil }
      return (app, target.id, target.path)
    }
  }

  func runningApps(for packages: [UpgradePackage]) -> [String] {
    runningAppNames(matchingRunningApps(for: packages))
  }

  private func runningAppNames(_ apps: [RunningCask]) -> [String] {
    Dictionary(grouping: apps) {
      $0.app.localizedName ?? $0.app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App"
    }.map { name, instances in
      instances.count == 1 ? name : "\(name) (\(instances.count))"
    }.sorted()
  }
  private func permitClose() -> Bool {
    if let update = operation.updateQuit, let id = operation.requestID {
      if update.isReopening {
        sendUpdate(["kind": "closeBlocked", "message": "Waiting for the updated apps to reopen."])
      } else {
        sendUpdate(update.prompt(requestID: id, preferences: preferences))
      }
      return false
    }
    guard
      operation.isExecuting || operation.hasPlan
    else {
      return true
    }
    sendUpdate([
      "kind": "closeBlocked",
      "message": operation.isExecuting
        ? "Keep BrewPeek open until Homebrew finishes. Closing now could interrupt the package operation."
        : "Wait for the current operation to finish or cancel the package confirmation before closing BrewPeek."
        ,
    ])
    return false
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { permitClose() }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    permitClose() ? .terminateNow : .terminateCancel
  }
}
