/// A point-in-time decision for menu validation, WebKit requests and native actions.
/// Read again after asynchronous work, since a different operation may now own the inventory.
struct DesktopAvailability {
  let refreshState: InventoryRefreshCoordinator.State
  let workerActive: Bool
  let busy: Bool
  let canStartStandaloneTask: Bool
  let canUseCurrentInventory: Bool
  let canRefreshFromMenu: Bool
  let canShowUpdates: Bool
  let canChangeMenuSettings: Bool
  let canRemoveApp: Bool
  let homebrewBlocksAppUpdate: Bool
  let canInstallAppUpdate: Bool

  @MainActor init(_ app: DesktopApp) {
    let operation = app.operation
    refreshState = !app.menuChecks.isChecking ? app.inventoryRefresh.state : .refreshing
    let backgroundWork = app.auxiliaryBusy || app.menuLifetime.stopping || refreshState == .refreshing
    workerActive = backgroundWork || operation.phase != .idle
    busy = workerActive || app.installingAppUpdate || app.webRecovery.isRestoring

    // An idle request may still own a plan. Allow approval but not an unrelated refresh.
    canStartStandaloneTask = !busy && !operation.hasRequest
    canUseCurrentInventory = !busy && refreshState == .idle
    canRefreshFromMenu = canStartStandaloneTask && !operation.hasQueuedUpdates && !app.terminating
    canShowUpdates = !operation.hasRequest && !app.terminating && !app.installingAppUpdate
    canChangeMenuSettings = !app.installingAppUpdate && !app.auxiliaryBusy
    canRemoveApp = canStartStandaloneTask && !app.appUpdates.checking && !operation.hasQueuedUpdates

    // Recheck these blockers after pausing the helper, while installation is already reserved.
    homebrewBlocksAppUpdate = backgroundWork || operation.hasRequest || operation.hasQueuedUpdates ||
      app.webRecovery.isRecovering || app.webRecovery.isRestoring || !app.openingApps.isEmpty
    canInstallAppUpdate = !homebrewBlocksAppUpdate && !app.appUpdates.checking &&
      !app.installingAppUpdate && !app.terminating
  }
}
