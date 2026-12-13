// Native Homebrew package operations. No package changes are simulated in this bundle.
let updateMode = 'ready',
  updatePlan = null,
  requestedKeys = [],
  previousResult = null;
let activeRequest = null;
let retryUpdateToken = null;
let operationKind = 'update';
let cleanupTaskID = null;
let processedPackages = 0;
let popupScroll = null,
  activity = [],
  activitySizes = [],
  activityBytes = 0,
  activityDirty = false,
  progressPackages = [],
  progressStates = {};
let popupReturnFocus = null;
let operationScrollPending = false;
const updateBusy = () =>
  ['checking', 'trusting', 'cancelling', 'discarding', 'running', 'verifying', 'refreshingInventory', 'confirming', 'recovering'].includes(updateMode);
const postUpdate = (message) => window.webkit.messageHandlers.packageUpdate.postMessage(message);
const bulk = document.createElement('button');
bulk.className = 'update-btn bulk';
bulk.textContent = 'Update all';
bulk.id = 'update-all';
bulk.hidden = true;
document.querySelector('.filter-actions').insertBefore(bulk, $('refresh'));
function syncPackageActions() {
  bulk.hidden = !allPackages.some((p) => p.availableVersion);
  syncActionAvailability();
}
const packageActionsUnavailable = () => installingAppUpdate || updateBusy() || inventoryRefreshState !== 'idle';
function syncActionAvailability() {
  const unavailable = packageActionsUnavailable();
  appInstallButton.disabled = !nativeAppInstallEnabled || updateBusy();
  bulk.disabled = unavailable;
  $('refresh').disabled = installingAppUpdate || updateBusy() || inventoryRefreshState === 'refreshing';
  document
    .querySelectorAll('[data-update], [data-uninstall], [data-version-cleanup], [data-retry], [data-reopen], #retry-check, #retry-plan, #retry-cleanup, #discard-cleanup')
    .forEach((b) => (b.disabled = unavailable));
}
function setUpdateMode(mode) {
  updateMode = mode;
  syncActionAvailability();
}
function clearOperationSummary() {
  $('operation-summary').replaceChildren();
  $('operation-summary').hidden = true;
  $('operation-anchor').hidden = true;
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
  heading.innerHTML = `<div class="eyebrow" id="operation-phase">${esc(phase)}</div><h3>${running ? '<span class="pulse"></span>' : ''}<span${running ? ' id="operation-title"' : ''}>${esc(title)}</span></h3>`;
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
    scrollOperationIntoView();
  };
  actions.append(view);
  if (!running) {
    const dismiss = document.createElement('button');
    dismiss.className = 'subtle-btn';
    dismiss.id = 'dismiss';
    dismiss.textContent = 'Close results';
    actions.append(dismiss);
  }
  summary.replaceChildren(heading, actions);
  summary.hidden = false;
  $('operation-anchor').hidden = false;
  updateOperationSummaryHeight();
}
function scrollOperationIntoView() {
  const frame = document.querySelector('#operation .operation');
  if (!frame) return;
  if (popupScroll || document.querySelector('dialog[open]')) {
    operationScrollPending = true;
    return;
  }
  operationScrollPending = false;
  const toolbarHeight = document.querySelector('.toolbar').getBoundingClientRect().height;
  const anchor = $('operation-summary').hidden ? frame : $('operation-anchor');
  const spacing = anchor === frame ? parseFloat(getComputedStyle(frame).marginTop) : 0;
  const top = scrollY + anchor.getBoundingClientRect().top - toolbarHeight - spacing;
  scrollTo(scrollX, Math.max(0, top));
}
function checkChanges(keys, trigger = document.activeElement, operation = 'update') {
  if (updateBusy() || inventoryRefreshState !== 'idle' || !keys.length) return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  retryUpdateToken = null;
  operationKind = operation;
  requestedKeys = keys;
  activeRequest = crypto.randomUUID();
  showChecking();
  postUpdate({ action: operationKind === 'version-cleanup' ? 'prepareVersions' : operationKind === 'uninstall' ? 'prepareUninstall' : 'prepare', keys, requestID: activeRequest });
}
function retryOperation(trigger) {
  if (operationKind === 'update' && retryUpdateToken) {
    if (updateBusy() || inventoryRefreshState !== 'idle') return;
    const token = retryUpdateToken;
    retryUpdateToken = null;
    activeRequest = crypto.randomUUID();
    showChecking('Rechecking the confirmed plan…');
    postUpdate({ action: 'start', token, requestID: activeRequest });
  } else if (operationKind === 'cleanup-discard') confirmDiscardCleanup(trigger);
  else if (operationKind === 'cleanup') checkCleanup(trigger);
  else checkChanges(requestedKeys, trigger, operationKind === 'trust' ? 'update' : operationKind);
}
$('quit-update-apps').onclick = (event) => {
  // A new confirmation can arrive between the two clicks of a double-click.
  if (event.detail > 1 || event.currentTarget.disabled) return;
  const { quitToken } = event.currentTarget.dataset;
  if (updateMode !== 'check-failed' || !retryUpdateToken || !quitToken) return;
  event.currentTarget.disabled = true;
  postUpdate({ action: 'quitUpdateApps', token: retryUpdateToken, quitToken, requestID: activeRequest });
};
$('retry-plan').onclick = () => retryOperation($('retry-plan'));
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
  retryUpdateToken = null;
  if (['discarding', 'trusting'].includes(updateMode)) return false;
  const pending = updateMode === 'checking';
  updatePlan = null;
  setUpdateMode(pending ? 'cancelling' : previousResult ? 'result' : 'ready');
  if (activeRequest) postUpdate({ action: 'cancel', requestID: activeRequest });
  if (!pending) activeRequest = null;
  return true;
}
$('cancel').onclick = () => {
  if (cancelUpdate()) $('confirm').close();
};
$('confirm').addEventListener('cancel', (event) => {
  if (!cancelUpdate()) event.preventDefault();
});
$('start').onclick = () => {
  const token = updatePlan?.token;
  if (!token) return;
  const versions = [...$('confirm-list').querySelectorAll('[data-remove-version]:checked')].map(input => input.dataset.removeVersion);
  activeRequest = crypto.randomUUID();
  showChecking(operationKind === 'cleanup-discard' ? 'Discarding saved cleanup…' : 'Rechecking the confirmed plan…');
  if (operationKind === 'cleanup-discard') {
    setUpdateMode('discarding');
    $('confirm-copy').textContent = 'Removing the saved cleanup task. Installed packages stay on this Mac.';
    $('cancel').disabled = true;
  }
  postUpdate({ action: operationKind === 'trust' ? 'startTrust' : operationKind === 'version-cleanup' ? 'startVersions' : operationKind === 'cleanup-discard' ? 'discardCleanup' : operationKind === 'cleanup' ? 'startCleanup' : operationKind === 'uninstall' ? 'startUninstall' : 'start', token, versions, requestID: activeRequest });
};
$('packages').addEventListener(
  'click',
  (event) => {
    const button = event.target.closest('[data-update], [data-uninstall], [data-version-cleanup]');
    if (!button) return;
    event.stopImmediatePropagation();
    checkChanges([button.dataset.versionCleanup || button.dataset.uninstall || button.dataset.update], button, button.hasAttribute('data-version-cleanup') ? 'version-cleanup' : button.hasAttribute('data-uninstall') ? 'uninstall' : 'update');
  },
  true
);
bulk.onclick = () => checkChanges(allPackages.filter((p) => p.availableVersion).map(key), bulk);
function showOperationError(event) {
  clearProgressData();
  if (['checking', 'trusting', 'discarding', 'confirming', 'check-failed'].includes(updateMode)) {
    showCheckError(event);
    return;
  }
  updatePlan = null;
  activeRequest = null;
  setUpdateMode(previousResult ? 'result' : 'ready');
  if (previousResult) paintResult(previousResult);
  else {
    clearOperationSummary();
    $('operation').innerHTML =
      `<section class="operation"><div class="eyebrow">OPERATION FAILED</div><h3>Could not complete the operation</h3><p>Review the details and try again.</p><details open><summary>Details</summary><pre>${esc(event.message)}</pre></details><div class="dialog-actions"><button class="subtle-btn" id="retry-check">Retry check</button></div></section>`;
  }
  if ($('retry-check'))
    $('retry-check').onclick = () => retryOperation($('retry-check'));
  if (previousResult) showNotice('Could not complete the operation', event.message);
  finishNotice();
}
window.receiveUpdate = function (event) {
  if (event.kind === 'cancelled' && !event.requestID) return;
  if (event.requestID && event.requestID !== activeRequest) return;
  if (updateMode === 'cancelling' && ['checking', 'plan', 'error'].includes(event.kind)) return;
  switch (event.kind) {
    case 'recoveryChecking':
      setUpdateMode('recovering');
      break;
    case 'recoveryEmpty':
      setUpdateMode(previousResult ? 'result' : 'ready');
      break;
    case 'recoveryError':
      setUpdateMode(previousResult ? 'result' : 'ready');
      showNotice('Could not restore cleanup', event.message);
      break;
    case 'cleanupDiscarded':
      $('confirm').close();
      updatePlan = null; activeRequest = null; cleanupTaskID = null;
      if (previousResult) {
        delete previousResult.recoveryID; delete previousResult.pendingCleanup; delete previousResult.recovered;
        paintResult(previousResult);
      }
      setUpdateMode(previousResult ? 'result' : 'ready');
      break;
    case 'trusting':
      setUpdateMode('trusting');
      setConfirmState('checking');
      $('confirm-title').textContent = 'Saving approved trust changes…';
      $('confirm-copy').textContent = 'No package update has started. Keep BrewPeek open until Homebrew finishes.';
      $('cancel').disabled = true;
      break;
    case 'checking':
      if (event.operation) operationKind = event.operation;
      showChecking(event.message);
      break;
    case 'plan':
      showPlan(event.plan, event.changed);
      break;
    case 'cancelled':
      retryUpdateToken = null;
      activeRequest = null;
      setUpdateMode(previousResult ? 'result' : 'ready');
      restoreCancelledFocus();
      break;
    case 'started':
      retryUpdateToken = null;
      $('confirm').close();
      updatePlan = null;
      beginProgress(event.plan);
      break;
    case 'progress':
      progressPackages = event.packages;
      progressStates = event.states;
      paintProgress(event.processed);
      break;
    case 'activity': {
      if (event.packages) progressPackages = event.packages;
      if (event.states) progressStates = event.states;
      appendActivity(event.line);
      paintActivity();
      if (event.packages || event.states || event.processed !== undefined)
        paintProgress(event.processed);
      break;
    }
    case 'verifying':
      setUpdateMode('verifying');
      $('operation-phase').textContent = 'VERIFYING RESULTS';
      $('operation-title').textContent = ['uninstall', 'cleanup', 'version-cleanup'].includes(operationKind) ? 'Checking package registrations' : 'Checking installed versions';
      $('operation-copy').hidden = false;
      $('operation-copy').textContent = ['uninstall', 'cleanup', 'version-cleanup'].includes(operationKind) ? 'Confirming removal before reporting success.' : 'Confirming actual versions before reporting success.';
      paintProgress();
      break;
    case 'refreshingInventory':
      setUpdateMode('refreshingInventory');
      $('operation-phase').textContent = 'PACKAGE OPERATION FINISHED';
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
      // The inventory owns the snapshot; retained results only need display and retry data.
      const { snapshot, ...result } = event;
      updatePlan = null;
      activeRequest = null;
      clearProgressData();
      previousResult = result;
      setUpdateMode('result');
      if (snapshot) window.setInventory(snapshot, { preserveView: false });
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
      showOperationError(event);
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
      if ($('quit-status')) $('quit-status').hidden = !event.scheduled;
      break;
    case 'reopeningForQuit':
      if ($('notice').open && $('notice').dataset.kind === 'update-quit') $('notice').close();
      $('operation-phase').textContent = 'UPDATE FINISHED';
      $('operation-title').textContent = 'Reopening updated apps';
      $('operation-copy').hidden = true;
      break;
  }
};
function checkCleanup(trigger = document.activeElement) {
  if (!cleanupTaskID || updateBusy() || inventoryRefreshState !== 'idle') return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  operationKind = 'cleanup'; requestedKeys = [];
  activeRequest = crypto.randomUUID();
  showChecking('Checking remaining dependencies…');
  postUpdate({action: 'prepareCleanup', recoveryID: cleanupTaskID, requestID: activeRequest});
}
// A terminated web process is restored only after the native worker finishes.
// Replaying display events never posts a package command back to Swift.
window.restoreUpdateState = function (events) {
  for (const event of events) {
    activeRequest = event.requestID || null;
    if (event.retryKeys) requestedKeys = event.retryKeys;
    if (event.plan) {
      operationKind = event.plan.operation || 'update';
      requestedKeys = event.plan.operation === 'trust' ? event.plan.keys : event.plan.operation === 'version-cleanup'
        ? [event.plan.key]
        : operationKind === 'cleanup-discard' ? [] : event.plan.packages.filter((p) => p.reason === 'Selected').map((p) => p.id);
    } else if (event.kind === 'result') {
      operationKind = event.operation || 'update';
      requestedKeys = event.retryKeys || [];
    }
    window.receiveUpdate(event);
  }
};
