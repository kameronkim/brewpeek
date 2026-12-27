// UI decisions only. Native handlers validate the request again before starting any work.
const busyModes = new Set([
  'checking', 'trusting', 'cancelling', 'discarding', 'running', 'verifying', 'refreshingInventory', 'confirming'
]);

function updateBusy() {
  return recoveringCleanup || busyModes.has(updateMode);
}

function canInstallAppUpdate() {
  return nativeAppInstallEnabled && !updateBusy() && !queuedUpdates.size;
}

function canRefreshInventory() {
  return !installingAppUpdate && !updateBusy() && inventoryRefreshState !== 'refreshing';
}

function packageActionsUnavailable() {
  return installingAppUpdate || updateBusy() || inventoryRefreshState !== 'idle';
}

function canPrepareChanges(operation, trigger) {
  if (packageActionsUnavailable()) return false;
  // Only the queue's own review or retry may submit a pending batch.
  if (!queuedUpdates.size) return true;
  return operation === 'update' && (trigger === $('queue-review') || trigger === $('retry-plan'));
}

function queueRequiresRefresh() {
  return queueNeedsRefresh || inventoryRefreshState === 'failed';
}

function showsQueueAction() {
  if (quitScheduled) return false;
  if (updateMode === 'result') return queuedUpdates.size > 0 && !queueRequiresRefresh();
  if (queueNeedsRefresh) return false;
  return updateMode === 'running' && currentRequest.kind === 'update' && Boolean(currentRequest.id) &&
    progressPackages.length > 0;
}

function canEnqueue() {
  return showsQueueAction() && (updateMode === 'running' || !packageActionsUnavailable());
}

function packageChangesBlocked() {
  return packageActionsUnavailable() || queuedUpdates.size > 0;
}

function dequeueLocked() {
  return updateBusy() && !canEnqueue();
}

function actionKind(p) {
  const id = key(p);
  if (runningUpdates.has(id)) return 'working';
  if (queuedUpdates.has(id)) return 'queued';
  if (!p.availableVersion) return 'inspect';
  return showsQueueAction() ? 'enqueue' : 'update';
}

function selectableUpdate(id) {
  return packagesByID.get(id)?.availableVersion && !runningUpdates.has(id) && !queuedUpdates.has(id);
}
