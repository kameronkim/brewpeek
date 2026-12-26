// Native Homebrew package operations. No package changes are simulated in this bundle.
const operationConfig = {
  update: {
    prepare: 'prepare', start: 'start', button: 'Update',
    heading: 'PACKAGE UPDATE', list: 'Packages to update',
    checking: 'Checking packages and dependencies…', error: 'Could not check updates',
    note: 'Homebrew may also update related packages.',
    phase: 'UPDATE IN PROGRESS', progressTitle: 'Updating packages'
  },
  uninstall: {
    prepare: 'prepareUninstall', start: 'startUninstall', button: 'Uninstall',
    heading: 'PACKAGE UNINSTALL', list: 'Packages to uninstall',
    checking: 'Checking package and dependencies…', error: 'Could not prepare uninstall',
    note: 'Settings and support files may remain.',
    phase: 'UNINSTALL IN PROGRESS', progressCopy: 'Homebrew is removing the selected package and any confirmed unused dependencies.'
  },
  'version-cleanup': {
    prepare: 'prepareVersions', start: 'startVersions', button: 'Remove selected versions',
    heading: 'VERSION CLEANUP', list: 'Installed versions',
    checking: 'Checking old versions…', error: 'Could not review versions',
    note: 'Only selected old versions are removed. Package caches and dependencies are kept.',
    phase: 'VERSION CLEANUP IN PROGRESS', progressTitle: 'Removing old versions',
    progressCopy: 'Homebrew is removing only the selected old versions.'
  },
  cleanup: {
    prepare: 'prepareCleanup', start: 'startCleanup', button: 'Remove dependencies',
    heading: 'DEPENDENCY CLEANUP', list: 'Remaining dependencies',
    checking: 'Checking remaining dependencies…', error: 'Could not prepare cleanup',
    note: 'Shared, directly installed, pinned, and changed installations are kept.',
    phase: 'CLEANUP IN PROGRESS', progressTitle: 'Removing unused dependencies',
    progressCopy: 'Homebrew is removing the confirmed remaining dependencies.'
  },
  'cleanup-discard': {
    prepare: 'prepareDiscardCleanup', start: 'discardCleanup', button: 'Discard task',
    heading: 'DEPENDENCY CLEANUP', checking: 'Checking remaining dependencies…', error: 'Could not discard cleanup'
  },
  trust: {
    start: 'startTrust', button: 'Trust packages',
    heading: 'PACKAGE TRUST', list: 'Packages requiring trust',
    checking: 'Checking packages and dependencies…', error: 'Could not check updates',
    note: 'Only the listed packages will be trusted. You will review updates separately.'
  }
};

let updateMode = 'ready';
let currentRequest = { kind: 'update', keys: [] };
let previousResult = null;
let recoveringCleanup = false;
let processedPackages = 0;
let popupScroll = null,
  activity = [],
  activitySizes = [],
  activityBytes = 0,
  activityDirty = false,
  progressPackages = [],
  progressStates = {};
let popupReturnFocus = null;
const updateBusy = () => recoveringCleanup ||
  ['checking', 'trusting', 'cancelling', 'discarding', 'running', 'verifying', 'refreshingInventory', 'confirming'].includes(updateMode);
const postUpdate = (message) => window.webkit.messageHandlers.packageUpdate.postMessage(message);
const bulk = $('update-all');
function syncPackageActions() {
  bulk.hidden = !allPackages.some((p) => p.availableVersion);
  syncActionAvailability();
}
const packageActionsUnavailable = () => installingAppUpdate || updateBusy() || inventoryRefreshState !== 'idle';
function syncActionAvailability() {
  const unavailable = packageActionsUnavailable();
  appInstallButton.disabled = !nativeAppInstallEnabled || updateBusy() || queuedUpdates.size > 0;
  bulk.disabled = unavailable || queuedUpdates.size > 0;
  $('refresh').disabled = installingAppUpdate || updateBusy() || inventoryRefreshState === 'refreshing';
  for (const button of document.querySelectorAll(
    '[data-update], [data-uninstall], [data-version-cleanup], #retry-cleanup, #discard-cleanup'
  )) button.disabled = unavailable || queuedUpdates.size > 0;
  for (const button of document.querySelectorAll('[data-reopen], #retry-plan')) button.disabled = unavailable;
  syncQueueActions();
}
function setUpdateMode(mode) {
  if (updateMode === 'discarding' && mode !== 'discarding' && $('notice').dataset.kind === 'exit') {
    $('notice').close();
  }
  updateMode = mode;
  syncActionAvailability();
}
function clearOperationSummary() {
  $('operation-summary').replaceChildren();
  $('operation-summary').hidden = true;
  $('operation-panel').close();
  updateOperationSummaryHeight();
}
function updateOperationSummaryHeight() {
  const summary = $('operation-summary');
  document.documentElement.style.setProperty(
    '--operation-summary-height', summary.hidden ? '0px' : `${summary.getBoundingClientRect().height}px`
  );
}
new ResizeObserver(updateOperationSummaryHeight).observe($('operation-summary'));
function renderOperationSummary(phase, title, running) {
  const summary = $('operation-summary');
  const heading = document.createElement('div');
  heading.className = 'operation-summary-heading';
  heading.innerHTML = `<h3>${running ? '<span class="pulse"></span>' : ''}<span${running ? ' id="operation-title"' : ''}>${esc(title)}</span></h3>`;
  const actions = document.createElement('div');
  actions.className = 'operation-summary-actions';
  if (running) {
    const processed = document.createElement('span');
    processed.id = 'processed';
    processed.className = 'operation-summary-count';
    actions.append(processed);
  }
  const view = document.createElement('button');
  view.className = 'subtle-btn';
  view.id = 'operation-view';
  view.textContent = running ? 'View progress' : 'View results';
  view.onclick = () => {
    const details = document.querySelector('#operation details:not([hidden])');
    if (details) details.open = true;
    lockBackground();
    $('operation-panel').showModal();
  };
  const review = document.createElement('button');
  review.id = 'queue-review';
  review.className = 'subtle-btn';
  review.onclick = reviewQueuedUpdates;
  actions.append(review, view);
  if (!running) {
    const dismiss = document.createElement('button');
    dismiss.className = 'subtle-btn';
    dismiss.id = 'dismiss';
    dismiss.textContent = 'Close results';
    actions.append(dismiss);
  }
  summary.replaceChildren(heading, actions);
  summary.hidden = false;
  $('operation-heading').textContent = phase;
  syncQueueActions();
  updateOperationSummaryHeight();
}
function submitOperation(request, message, { kind, keys, recoveryID } = currentRequest) {
  currentRequest = { id: crypto.randomUUID(), kind, keys, recoveryID };
  const discard = operationConfig['cleanup-discard'];
  if (request.action === discard.prepare) setUpdateMode('checking');
  else showChecking(message);
  if (request.action === discard.start) {
    setUpdateMode('discarding');
    $('confirm-copy').textContent = 'Removing the saved cleanup task. Installed packages stay on this Mac.';
    $('cancel').disabled = true;
  }
  postUpdate({ ...request, requestID: currentRequest.id });
}
function finishRequest() {
  currentRequest = { kind: 'update', keys: [] };
  setUpdateMode(previousResult ? 'result' : 'ready');
}
function checkChanges(keys, trigger = document.activeElement, operation = 'update') {
  if (packageActionsUnavailable() || !keys.length) return;
  if (queuedUpdates.size && (operation !== 'update' || trigger !== $('queue-review') &&
      trigger !== $('retry-plan'))) return;
  if (inspector.open) inspector.close();
  if ($('operation-panel').open) $('operation-panel').close();
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  submitOperation({ action: operationConfig[operation].prepare, keys }, undefined, { kind: operation, keys: [...keys] });
}
function usesSavedCleanup(kind) {
  return kind === 'cleanup' || kind === 'cleanup-discard';
}
function canRetryPlan() {
  const { kind, keys, recoveryID, retryToken } = currentRequest;
  if (usesSavedCleanup(kind)) return Boolean(recoveryID);
  if (kind === 'update' && retryToken) return true;
  return (kind === 'update' || kind === 'trust') && keys?.length > 0 &&
    keys.every(id => packagesByID.get(id)?.availableVersion);
}
function syncPlanRetry() {
  if (updateMode !== 'check-failed') return;
  const retry = $('retry-plan');
  const focused = document.activeElement === retry;
  retry.hidden = !canRetryPlan();
  if (retry.hidden && focused) $('cancel').focus({ preventScroll: true });
}
$('retry-plan').onclick = ({ currentTarget }) => {
  if (updateMode !== 'check-failed' || packageActionsUnavailable() || !canRetryPlan()) return;
  const { kind, keys, recoveryID, retryToken } = currentRequest;
  if (retryToken) {
    submitOperation({ action: operationConfig.update.start, token: retryToken }, 'Rechecking the confirmed plan…');
  } else if (usesSavedCleanup(kind)) reviewCleanup(kind, currentTarget, recoveryID);
  else checkChanges(keys, currentTarget);
};
$('quit-update-apps').onclick = (event) => {
  // A new confirmation can arrive between the two clicks of a double-click.
  if (event.detail > 1 || event.currentTarget.disabled) return;
  const { quitToken } = event.currentTarget.dataset;
  if (updateMode !== 'check-failed' || !currentRequest.retryToken || !quitToken) return;
  event.currentTarget.disabled = true;
  postUpdate({ action: 'quitUpdateApps', token: currentRequest.retryToken, quitToken, requestID: currentRequest.id });
};
// IDs remain the execution/state keys; qualify only names shared by distinct targets.
function operationPackageNotes(packages, { includeReason = true } = {}) {
  const identities = new Map();
  for (const p of packages) {
    if (!identities.has(p.name)) identities.set(p.name, new Set());
    identities.get(p.name).add(p.id || p.name);
  }
  return new Map(packages.map(p => {
    const reason = includeReason ? p.relationship || p.reason : '';
    if (identities.get(p.name).size < 2) return [p.id, reason];
    const [kind, fullName = ''] = (p.id || '').split(':');
    const type = p.type || kind;
    const parts = fullName.split('/');
    const tap = parts.length === 3 ? parts.slice(0, 2).join('/')
      : type === 'formula' ? 'homebrew/core' : type === 'cask' ? 'homebrew/cask' : '';
    return [p.id, [type === 'formula' ? 'Formula' : type === 'cask' ? 'Cask' : type, tap, reason].filter(Boolean).join(' · ')];
  }));
}

function cancelUpdate() {
  currentRequest.retryToken = null;
  if (['discarding', 'trusting'].includes(updateMode)) return false;
  if (currentRequest.id) postUpdate({ action: 'cancel', requestID: currentRequest.id });
  if (updateMode === 'checking') {
    currentRequest.plan = null;
    setUpdateMode('cancelling');
  } else finishRequest();
  return true;
}
$('cancel').onclick = () => {
  if (cancelUpdate()) $('confirm').close();
};
$('confirm').addEventListener('cancel', (event) => {
  if (!cancelUpdate()) event.preventDefault();
});
$('start').onclick = () => {
  const token = currentRequest.plan?.token;
  if (!token) return;
  const versions = [...$('confirm-list').querySelectorAll('[data-remove-version]:checked')].map(input => input.dataset.removeVersion);
  submitOperation({ action: operationConfig[currentRequest.kind].start, token, versions },
    currentRequest.kind === 'cleanup-discard' ? 'Discarding saved cleanup…' : 'Rechecking the confirmed plan…');
};
function reviewUpdates(button, origin = button) {
  if (button.disabled) return;
  const keys = button === bulk
    ? allPackages.filter(p => p.availableVersion).map(key)
    : [button.dataset.update];
  checkChanges(keys, origin);
}

$('packages').addEventListener('click', event => {
  const row = event.target.closest('.package-row');
  if (row) selectPackageRow(row);
  if (event.target.closest('[data-enqueue], [data-dequeue]')) {
    event.stopImmediatePropagation();
    queueAction(event);
    return;
  }
  const button = event.target.closest('[data-update], [data-uninstall], [data-version-cleanup]');
  if (!button) return;
  event.stopImmediatePropagation();
  const { versionCleanup, uninstall } = button.dataset;
  if (versionCleanup) checkChanges([versionCleanup], button, 'version-cleanup');
  else if (uninstall) checkChanges([uninstall], button, 'uninstall');
  else reviewUpdates(button);
}, true);
bulk.onclick = () => reviewUpdates(bulk);

function clearSavedCleanup() {
  if (!previousResult?.recoveryID) return;
  delete previousResult.recoveryID;
  delete previousResult.pendingCleanup;
  delete previousResult.recovered;
  paintResult(previousResult);
}
function receiveCleanupRecovery(event) {
  recoveringCleanup = event.kind === 'recoveryChecking';
  if (event.kind === 'recoveryError') showNotice('Could not restore cleanup', event.message);
  if (event.kind === 'recoveryEmpty') clearSavedCleanup();
  // An inspection failure says nothing about whether the saved task still exists.
  if (event.kind !== 'recoveryEmpty' && !event.recovered) return;
  if (currentRequest.recoveryID &&
      (currentRequest.recoveryID !== event.recoveryID || (currentRequest.kind === 'cleanup' && !event.pendingCleanup))) {
    currentRequest.recoveryID = null;
    syncPlanRetry();
  }
}
window.receiveUpdate = function (event) {
  if (event.kind === 'queueChanged') {
    receiveQueue(event.queue);
    syncActionAvailability();
    return;
  }
  if (['cancelled', 'rejected'].includes(event.kind) && !event.requestID) return;
  if (event.requestID && event.requestID !== currentRequest.id) return;
  if (updateMode === 'cancelling' && ['checking', 'plan', 'error'].includes(event.kind)) return;
  receiveQueue(event.queue);
  switch (event.kind) {
    case 'recoveryChecking':
    case 'recoveryEmpty':
    case 'recoveryError':
      receiveCleanupRecovery(event);
      syncActionAvailability();
      break;
    case 'cleanupDiscarded':
      $('confirm').close();
      clearSavedCleanup();
      finishRequest();
      break;
    case 'trusting':
      setUpdateMode('trusting');
      setConfirmState('checking');
      $('confirm-title').textContent = 'Saving approved trust changes…';
      $('confirm-copy').textContent = 'No package update has started. Keep BrewPeek open until Homebrew finishes.';
      $('cancel').disabled = true;
      break;
    case 'checking':
      if (event.operation) currentRequest.kind = event.operation;
      showChecking(event.message);
      break;
    case 'plan':
      showPlan(event.plan, event.changed);
      break;
    case 'rejected':
    case 'cancelled':
      if (event.plan && event.ownerID) {
        currentRequest.id = event.ownerID;
        showPlan(event.plan, true);
        break;
      }
      $('confirm').close();
      finishRequest();
      restoreCancelledFocus();
      break;
    case 'started':
      currentRequest.retryToken = null;
      $('confirm').close();
      currentRequest.plan = null;
      $('operation-panel').close();
      beginProgress(event.plan);
      break;
    case 'progress':
      progressPackages = event.packages;
      updateRunningPackages(progressPackages);
      progressStates = event.states;
      paintProgress(event.processed);
      break;
    case 'activity': {
      if (event.packages) {
        progressPackages = event.packages;
        updateRunningPackages(progressPackages);
      }
      if (event.states) progressStates = event.states;
      appendActivity(event.line);
      paintActivity();
      if (event.packages || event.states || event.processed !== undefined)
        paintProgress(event.processed);
      break;
    }
    case 'verifying':
      setUpdateMode('verifying');
      $('operation-heading').textContent = 'VERIFYING RESULTS';
      $('operation-title').textContent = ['uninstall', 'cleanup', 'version-cleanup'].includes(currentRequest.kind) ? 'Checking package registrations' : 'Checking installed versions';
      $('operation-copy').hidden = false;
      $('operation-copy').textContent = ['uninstall', 'cleanup', 'version-cleanup'].includes(currentRequest.kind) ? 'Confirming removal before reporting success.' : 'Confirming actual versions before reporting success.';
      paintProgress();
      break;
    case 'refreshingInventory':
      setUpdateMode('refreshingInventory');
      $('operation-heading').textContent = 'PACKAGE OPERATION FINISHED';
      $('operation-title').textContent = 'Refreshing inventory…';
      $('operation-copy').hidden = true;
      $('processed').hidden = true;
      $('overall-fill').parentElement.hidden = true;
      $('discovered').hidden = true;
      $('progress-items').hidden = true;
      $('operation-view').textContent = 'View activity';
      break;
    case 'result': {
      const view = captureInventoryView();
      // The inventory owns the snapshot. Do not retain a second copy in the results.
      const { snapshot, ...result } = event;
      clearProgressData();
      previousResult = result;
      if (event.recovered) receiveCleanupRecovery(result);
      if (!event.recovered || !currentRequest.id) finishRequest();
      if (snapshot) window.setInventory(snapshot, { preserveView: false, retainSecurity: false });
      paintResult(result);
      restoreInventoryView(view);
      syncActionAvailability();
      finishNotice();
      break;
    }
    case 'reopenFinished': {
      if (!previousResult?.reopenApps?.[event.token] || previousResult.requestID !== event.resultID) break;
      if (event.message) {
        showNotice('Could not reopen app', event.message);
      } else {
        delete previousResult.reopenApps[event.token];
        document.querySelector(`[data-reopen="${CSS.escape(event.token)}"]`)?.remove();
      }
      break;
    }
    case 'appQuitRequested':
      if (updateMode === 'check-failed' || updateMode === 'checking') showCheckError(event);
      break;
    case 'error':
      showCheckError(event);
      break;
    case 'closeBlocked':
      showNotice('Operation in progress', event.message, '', 'exit');
      break;
    case 'offerUpdateQuit': {
      if ($('notice').open && $('notice').dataset.kind === 'update-quit') break;
      showNotice('Update in progress', 'BrewPeek can quit after all packages update successfully.', '', 'update-quit');
      const apps = event.apps;
      if (apps.length) {
        $('notice-reopen-label').textContent = `Reopen ${apps.length === 1 ? apps[0] : apps.length + ' apps'} before quitting`;
        $('notice-reopen-option').hidden = false;
      }
      $('notice-reopen').checked = apps.length > 0 && event.reopen;
      $('notice-ok').focus({ preventScroll: true });
      break;
    }
    case 'quitScheduled':
      quitScheduled = event.scheduled;
      syncQueueActions();
      if ($('quit-status')) $('quit-status').hidden = !event.scheduled;
      break;
    case 'reopeningForQuit':
      if ($('notice').open && $('notice').dataset.kind === 'update-quit') $('notice').close();
      $('operation-heading').textContent = 'UPDATE FINISHED';
      $('operation-title').textContent = 'Reopening updated apps';
      $('operation-copy').hidden = true;
      break;
  }
};
function reviewCleanup(kind, trigger, recoveryID) {
  if (!recoveryID || packageActionsUnavailable()) return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  $('operation-panel').close();
  submitOperation({ action: operationConfig[kind].prepare, recoveryID },
    operationConfig[kind].checking, { kind, keys: [], recoveryID });
}
// A terminated web process is restored only after the native worker finishes.
// Replaying display events never posts a package command back to Swift.
window.restoreUpdateState = function (events) {
  for (const event of events) {
    const { plan } = event;
    const kind = plan?.operation || event.operation || currentRequest.kind;
    const keys = plan?.keys || event.retryKeys ||
      plan?.packages?.filter(p => p.reason === 'Selected').map(p => p.id) || [];
    currentRequest = { id: event.requestID, kind, keys, recoveryID: plan?.recoveryID || event.recoveryID };
    window.receiveUpdate(event);
  }
};
