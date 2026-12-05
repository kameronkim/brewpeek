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
let pendingCancelFocus = null;
let operationScrollPending = false;
const updateBusy = () =>
  ['checking', 'trusting', 'cancelling', 'discarding', 'running', 'verifying', 'confirming', 'recovering'].includes(updateMode);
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
function syncActionAvailability() {
  const unavailable = installingAppUpdate || updateBusy() || inventoryRefreshState !== 'idle';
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
    const details = document.querySelector('#operation details');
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
function lockBackground() {
  if (popupScroll) return;
  popupReturnFocus ||= captureInventoryFocus();
  popupScroll = { x: scrollX, y: scrollY };
  document.documentElement.classList.add('modal-open');
  document.body.classList.add('modal-open');
}
function unlockBackground() {
  if (!popupScroll || document.querySelector('dialog[open]')) return;
  const saved = popupScroll;
  popupScroll = null;
  document.documentElement.classList.remove('modal-open');
  document.body.classList.remove('modal-open');
  scrollTo(saved.x, saved.y);
  restoreInventoryFocus(popupReturnFocus);
  if (updateMode === 'cancelling' && popupReturnFocus) {
    pendingCancelFocus = { origin: popupReturnFocus, interim: document.activeElement };
  }
  popupReturnFocus = null;
  if (operationScrollPending) scrollOperationIntoView();
}
function restoreCancelledFocus() {
  if (!pendingCancelFocus) return;
  const { origin, interim } = pendingCancelFocus;
  pendingCancelFocus = null;
  // Preparation can finish after the dialog closes. Respect any new user focus.
  if (!document.querySelector('dialog[open]') && document.activeElement === interim)
    restoreInventoryFocus(origin);
}
for (const dialog of document.querySelectorAll('dialog')) {
  dialog.addEventListener('close', unlockBackground);
  dialog.addEventListener('keydown', (event) => {
    if (event.key !== 'Tab' || event.altKey || event.ctrlKey || event.metaKey) return;
    const buttons = [...dialog.querySelectorAll('button:not(:disabled), input:not(:disabled)')].filter(
      (button) => button.getClientRects().length
    );
    if (!buttons.length) return;
    const index = buttons.indexOf(document.activeElement);
    // WKWebView otherwise includes the web view itself when wrapping a dialog.
    if (index < 0 || (event.shiftKey ? index === 0 : index === buttons.length - 1)) {
      event.preventDefault();
      buttons[event.shiftKey ? buttons.length - 1 : 0].focus({ preventScroll: true });
    }
  });
}
function showNotice(title, copy, command = '', kind = 'info') {
  // Native close prevention can arrive while the confirmation is open.
  $('notice').dataset.kind = kind;
  $('notice-title').textContent = title;
  $('notice-copy').textContent = copy;
  $('notice-command').textContent = command;
  $('notice-command').hidden = !command;
  $('notice-reopen-option').hidden = true;
  $('schedule-quit').hidden = kind !== 'update-quit';
  $('notice-ok').textContent = kind === 'update-quit' ? 'Keep open' : 'OK';
  lockBackground();
  if (!$('notice').open) $('notice').showModal();
}
$('notice-ok').onclick = () => {
  if ($('notice').dataset.kind === 'update-quit')
    postUpdate({ action: 'cancelScheduledQuit', requestID: activeRequest });
  $('notice').close();
};
$('notice').addEventListener('cancel', (event) => {
  if ($('notice').dataset.kind !== 'update-quit') return;
  event.preventDefault();
  $('notice-ok').click();
});
$('schedule-quit').onclick = () => {
  postUpdate({ action: 'scheduleQuit', requestID: activeRequest, reopen: $('notice-reopen').checked });
  $('notice').close();
};
$('notice').addEventListener('close', () => {
  if ($('notice').open) return;
  for (const id of ['notice-title', 'notice-copy', 'notice-command']) $(id).textContent = '';
});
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
function setConfirmState(mode) {
  delete $('confirm').dataset.issue;
  $('quit-update-apps').hidden = true;
  $('confirm').dataset.operation = operationKind;
  document.querySelector('.confirm-heading .eyebrow').textContent = operationKind === 'trust' ? 'PACKAGE TRUST' : operationKind === 'version-cleanup' ? 'VERSION CLEANUP' : operationKind.startsWith('cleanup') ? 'DEPENDENCY CLEANUP' : operationKind === 'uninstall' ? 'PACKAGE UNINSTALL' : 'PACKAGE UPDATE';
  $('start').disabled = false;
  $('start').textContent = operationKind === 'uninstall' ? 'Uninstall' : 'Update';
  document.querySelector('.confirm-bottom > p').textContent = operationKind === 'uninstall' ? 'Settings and support files may remain.' : 'Homebrew may also update related packages.';
  document.querySelector('.confirm-scroll').setAttribute('aria-label', operationKind === 'trust' ? 'Packages requiring trust' : operationKind === 'version-cleanup' ? 'Installed versions' : operationKind.startsWith('cleanup') ? 'Remaining dependencies' : operationKind === 'uninstall' ? 'Packages to uninstall' : 'Packages to update');
  $('confirm').dataset.state = mode;
  document.querySelector('.confirm-scroll').hidden = mode !== 'confirming';
  document.querySelector('.confirm-bottom > p').hidden = mode !== 'confirming';
  $('confirm-error').hidden = mode !== 'check-failed';
  $('start').hidden = mode !== 'confirming';
  $('retry-plan').hidden = mode !== 'check-failed';
  $('cancel').disabled = false;
  $('cancel').textContent = mode === 'check-failed' ? 'Close' : 'Cancel';
  lockBackground();
  if (!$('confirm').open) $('confirm').showModal();
}
function showChecking(message) {
  setUpdateMode('checking');
  $('confirm-title').textContent = message || 'Checking changes…';
  $('confirm-copy').textContent =
    operationKind === 'version-cleanup' ? 'Checking old versions…' : operationKind.startsWith('cleanup') ? 'Checking remaining dependencies…' : operationKind === 'uninstall'
      ? 'Checking package and dependencies…'
      : 'Checking packages and dependencies…';
  setConfirmState('checking');
  $('confirm-title').focus({ preventScroll: true });
}
function showCheckError(message, runningApps = [], token = null) {
  retryUpdateToken = operationKind === 'update' ? token : null;
  updatePlan = null;
  setUpdateMode('check-failed');
  setConfirmState('check-failed');
  if (runningApps.length) {
    $('confirm').dataset.issue = 'running-apps';
    $('quit-update-apps').hidden = !retryUpdateToken;
    $('quit-update-apps').disabled = false;
    $('quit-update-apps').textContent = runningApps.length === 1 ? 'Quit app' : 'Quit apps';
    $('confirm-title').textContent = 'Close apps to continue';
    $('confirm-copy').textContent = `Quit the apps below, then retry the ${operationKind === 'uninstall' ? 'uninstall' : 'update'}.`;
    $('confirm-error').innerHTML =
      `<ul class="running-apps" aria-label="Apps to close">${runningApps.map((name) => `<li><strong>${esc(name)}</strong><span>Running</span></li>`).join('')}</ul>`;
  } else {
    $('confirm-title').textContent = operationKind === 'version-cleanup' ? 'Could not review versions' : operationKind === 'cleanup-discard' ? 'Could not discard cleanup' : operationKind === 'cleanup' ? 'Could not prepare cleanup' : operationKind === 'uninstall' ? 'Could not prepare uninstall' : 'Could not check updates';
    $('confirm-copy').textContent = 'Review the details and try again.';
    $('confirm-error').innerHTML = `<pre>${esc(message)}</pre>`;
  }
  $('retry-plan').focus({ preventScroll: true });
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
$('quit-update-apps').onclick = () => {
  if (updateMode !== 'check-failed' || !retryUpdateToken) return;
  $('quit-update-apps').disabled = true;
  postUpdate({ action: 'quitUpdateApps', token: retryUpdateToken, requestID: activeRequest });
};
$('retry-plan').onclick = () => retryOperation($('retry-plan'));
// IDs remain the execution/state keys; qualify only names shared by distinct targets.
function operationPackageNotes(packages) {
  const identities = new Map();
  for (const p of packages) {
    if (!identities.has(p.name)) identities.set(p.name, new Set());
    identities.get(p.name).add(p.id || p.name);
  }
  return new Map(packages.map(p => {
    const reason = p.relationship || p.reason;
    if (identities.get(p.name).size < 2) return [p.id, reason];
    const [kind, fullName = ''] = (p.id || '').split(':');
    const type = p.type || kind;
    const parts = fullName.split('/');
    const tap = parts.length === 3 ? parts.slice(0, 2).join('/')
      : type === 'formula' ? 'homebrew/core' : type === 'cask' ? 'homebrew/cask' : '';
    return [p.id, [type === 'formula' ? 'Formula' : type === 'cask' ? 'Cask' : type, tap, reason].filter(Boolean).join(' · ')];
  }));
}

function showPlan(plan, changed) {
  retryUpdateToken = null;
  updatePlan = plan;
  operationKind = plan.operation || 'update';
  setUpdateMode('confirming');
  setConfirmState('confirming');
  const confirmHeaders = document.querySelectorAll('.confirm-table th');
  const confirmColumns = document.querySelectorAll('.confirm-table col');
  confirmHeaders[2].hidden = false;
  confirmColumns.forEach((column, i) => {
    column.hidden = false;
    column.style.width = [26, 37, 37][i] + '%';
  });
  if (operationKind === 'trust') {
    requestedKeys = plan.keys;
    document.querySelector('.confirm-heading .eyebrow').textContent = 'PACKAGE TRUST';
    $('confirm-title').textContent = 'Trust these packages?';
    $('confirm-copy').textContent = (changed ? 'The trust targets changed. Review them again. ' : '') + 'Homebrew requires trust before it can load these packages. This changes Homebrew trust settings; no package update will start.';
    const headers = document.querySelectorAll('.confirm-table th');
    headers[0].textContent = 'Package'; headers[1].textContent = 'Source'; headers[2].textContent = 'Trust';
    $('confirm-list').innerHTML = plan.packages.map(p => `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(p.type)}</small></td><td>${esc(p.source)}</td><td>Not trusted</td></tr>`).join('');
    $('start').textContent = 'Trust packages';
    document.querySelector('.confirm-bottom > p').textContent = 'Only the listed packages will be trusted. You will review updates separately.';
    return;
  }
  if (operationKind === 'version-cleanup') {
    const count = plan.packages.filter(p => p.removable).length;
    $('confirm-title').textContent = count ? 'Remove old versions?' : 'No versions to remove';
    $('confirm-copy').textContent = (changed ? 'Installed versions changed. Review them again. ' : '') + 'Choose the versions to remove. Current, linked, pinned, and required versions are kept.';
    const headers = document.querySelectorAll('.confirm-table th');
    headers[0].textContent = 'Name'; headers[1].textContent = 'Version'; headers[2].hidden = true;
    confirmColumns[0].style.width = '40%'; confirmColumns[1].style.width = '60%'; confirmColumns[2].hidden = true;
    $('confirm-list').innerHTML = plan.packages.map(p => `<tr><td>${p.removable ? `<label class="version-choice"><input type="checkbox" data-remove-version="${esc(p.version)}">${esc(p.name)}</label>` : `${esc(p.name)}<small class="dependency-note">${esc(p.reason)}</small>`}</td><td>${esc(p.version)}</td></tr>`).join('');
    $('start').textContent = 'Remove selected versions';
    $('start').disabled = true;
    $('confirm-list').onchange = () => { $('start').disabled = !$('confirm-list').querySelector('[data-remove-version]:checked'); };
    document.querySelector('.confirm-bottom > p').textContent = 'Only selected old versions are removed. Package caches and dependencies are kept.';
    document.querySelector('.confirm-scroll').scrollTop = 0;
    $('confirm-title').focus({preventScroll: true});
    return;
  }
  $('confirm-list').onchange = null;
  document.querySelector('.confirm-table th:first-child').textContent = 'Name';
  document.querySelector('.confirm-table th:nth-child(2)').textContent = 'Current';
  const cleanup = operationKind === 'cleanup';
  document.querySelector('.confirm-table th:nth-child(3)').textContent = cleanup ? 'Status' : 'New';
  if (cleanup) {
    $('confirm-title').textContent = plan.packages.length ? 'Remove remaining dependencies?' : 'No dependencies to remove';
    $('confirm-copy').textContent = (changed ? 'The plan changed. Review it before continuing. ' : '') + `${plan.rootName} is already uninstalled. ${plan.packages.length} unused ${plan.packages.length === 1 ? 'dependency is' : 'dependencies are'} ready to remove.`;
    $('confirm-list').innerHTML = [...plan.packages, ...(plan.kept || [])].map(p => `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(p.message || p.relationship || p.reason)}</small>${p.action === 'uninstall' ? confirmationNote(p.id) : ''}</td><td>${esc(p.version)}</td><td>${esc(p.status)}</td></tr>`).join('');
    $('start').textContent = plan.packages.length ? 'Remove dependencies' : 'Finish review';
    document.querySelector('.confirm-bottom > p').textContent = 'Shared, directly installed, pinned, and changed installations are kept.';
    document.querySelector('.confirm-scroll').scrollTop = 0;
    $('confirm-title').focus({ preventScroll: true });
    return;
  }
  $('confirm-title').textContent =
    operationKind === 'uninstall'
      ? `Uninstall ${plan.packages[0].name}?`
      : plan.selectedCount === 1 ? 'Update package?' : `Update ${plan.selectedCount} packages?`;
  $('confirm-copy').textContent =
    (changed ? 'The plan changed. Review it before continuing. ' : '') +
    (operationKind === 'uninstall' ? `Homebrew will uninstall this ${plan.packages[0].type === 'cask' ? 'Cask' : 'Formula'}${plan.packages.length > 1 ? ` and remove ${plan.packages.length - 1} unused ${plan.packages.length === 2 ? 'dependency' : 'dependencies'}` : ''}. ${plan.packages[0].type === 'formula' && plan.packages[0].installedVersions?.length > 1 ? 'All installed versions of this Formula will be removed. ' : ''}Shared and directly installed dependencies are kept.` : `${plan.selectedCount} selected · ${plan.packages.length - plan.selectedCount} additional changes.`) +
    (plan.excluded?.length ? ` Homebrew excluded: ${plan.excluded.join(', ')}.` : '');
  const notes = operationPackageNotes(plan.packages);
  $('confirm-list').innerHTML = plan.packages
    .map(
      (p) =>
        `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(notes.get(p.id))}</small>${confirmationNote(p.id)}</td><td>${p.action === 'install' ? 'Not installed' : esc(p.version)}</td><td>${esc(p.availableVersion)}</td></tr>`
    )
    .join('');
  document.querySelector('.confirm-scroll').scrollTop = 0;
}
function cancelUpdate() {
  retryUpdateToken = null;
  if (['discarding', 'trusting'].includes(updateMode)) return false;
  const pending = updateMode === 'checking';
  updatePlan = null;
  setUpdateMode(pending ? 'cancelling' : previousResult ? 'result' : 'ready');
  postUpdate({ action: 'cancel' });
  if (!pending) activeRequest = null;
  return true;
}
$('cancel').onclick = () => {
  if (cancelUpdate()) $('confirm').close();
};
$('confirm').addEventListener('cancel', (event) => {
  if (!cancelUpdate()) event.preventDefault();
});
$('confirm').addEventListener('close', () => {
  if ($('confirm').open) return;
  $('confirm-list').replaceChildren();
  $('confirm-error').replaceChildren();
});
$('confirm').addEventListener('keydown', (event) => {
  if (updateMode !== 'confirming' || event.altKey || event.ctrlKey || event.metaKey) return;
  const list = document.querySelector('.confirm-scroll');
  const positions = {
    ArrowDown: list.scrollTop + 40,
    ArrowUp: list.scrollTop - 40,
    PageDown: list.scrollTop + list.clientHeight,
    PageUp: list.scrollTop - list.clientHeight,
    Home: 0,
    End: list.scrollHeight
  };
  if (!(event.key in positions)) return;
  event.preventDefault();
  list.scrollTop = positions[event.key];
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
  postUpdate({ action: operationKind === 'trust' ? 'startTrust' : operationKind === 'version-cleanup' ? 'startVersions' : operationKind === 'cleanup-discard' ? 'discardCleanup' : operationKind === 'cleanup' ? 'startCleanup' : operationKind === 'uninstall' ? 'startUninstall' : 'start', token, versions, recoveryID: cleanupTaskID, requestID: activeRequest });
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
const activityByteLimit = 1_000_000;
const activityEncoder = new TextEncoder();
const activityDecoder = new TextDecoder();
function appendActivity(line) {
  let bytes = activityEncoder.encode(line);
  if (bytes.length > activityByteLimit) {
    let start = bytes.length - activityByteLimit;
    while ((bytes[start] & 0xc0) === 0x80) start++;
    bytes = bytes.subarray(start);
    line = activityDecoder.decode(bytes);
  }
  activity.push(line);
  // Count the separator too; the final entry has no trailing newline.
  activitySizes.push(bytes.length + 1);
  activityBytes += bytes.length + 1;
  while (activity.length > 1500 || activityBytes - 1 > activityByteLimit) {
    activityBytes -= activitySizes.shift();
    activity.shift();
  }
  activityDirty = true;
}
function paintActivity() {
  const log = $('activity-log');
  if (!activityDirty || !log || !$('progress-log').open) return;
  const bottom = log.scrollHeight - log.scrollTop - log.clientHeight < 30;
  log.textContent = activity.join('\n');
  activityDirty = false;
  if (bottom) log.scrollTop = log.scrollHeight;
}
function clearProgressData() {
  activity = [];
  activitySizes = [];
  activityBytes = 0;
  activityDirty = false;
  progressPackages = [];
  progressStates = {};
  processedPackages = 0;
}
function beginProgress(plan) {
  previousResult = null;
  operationKind = plan.operation || 'update';
  clearProgressData();
  progressPackages = plan.packages;
  setUpdateMode('running');
  $('operation').innerHTML =
    `<section class="operation" data-operation="${operationKind}"><p id="operation-copy"${operationKind === 'update' ? ' hidden' : ''}>${operationKind === 'version-cleanup' ? 'Homebrew is removing only the selected old versions.' : operationKind === 'cleanup' ? 'Homebrew is removing the confirmed remaining dependencies.' : operationKind === 'uninstall' ? 'Homebrew is removing the selected package and any confirmed unused dependencies.' : ''}</p><div class="progress-track"><div class="progress-fill" id="overall-fill"></div></div><p id="discovered" hidden>Additional related changes detected. The total includes these packages.</p><details id="progress-items"><summary id="progress-count"></summary><div class="bounded-list" id="progress-rows"></div></details><details id="progress-log"><summary>Show activity</summary><pre id="activity-log"></pre></details></section>`;
  const phase = operationKind === 'version-cleanup' ? 'VERSION CLEANUP IN PROGRESS' : operationKind === 'cleanup' ? 'CLEANUP IN PROGRESS' : operationKind === 'uninstall' ? 'UNINSTALL IN PROGRESS' : 'UPDATE IN PROGRESS';
  const title = operationKind === 'version-cleanup' ? 'Removing old versions' : operationKind === 'cleanup' ? 'Removing unused dependencies' : operationKind === 'uninstall' ? `Uninstalling ${plan.packages[0].name}` : 'Updating packages';
  renderOperationSummary(phase, title, true);
  if (operationKind === 'update') {
    const status = document.createElement('div');
    status.id = 'quit-status';
    status.hidden = true;
    status.innerHTML = '<span>Will quit when finished</span><button class="subtle-btn" aria-label="Cancel scheduled quit">Cancel</button>';
    status.querySelector('button').onclick = () => postUpdate({ action: 'cancelScheduledQuit', requestID: activeRequest });
    $('operation-copy').after(status);
  }
  $('progress-items').ontoggle = () => paintProgress();
  $('progress-log').ontoggle = paintActivity;
  paintProgress(0);
  scrollOperationIntoView();
}
function setProgressText(element, text) {
  if (element.textContent === text) return false;
  element.textContent = text;
  return true;
}
function paintProgress(processed = processedPackages) {
  processedPackages = processed;
  if (!$('progress-rows')) return;
  const fill = $('overall-fill');
  if (
    setProgressText($('processed'), `${processed} of ${progressPackages.length}`) ||
    !fill.style.width
  )
    fill.style.width = `${progressPackages.length ? (processed / progressPackages.length) * 100 : 0}%`;
  setProgressText($('progress-count'), `Package details · ${progressPackages.length}`);
  const undiscovered = !progressPackages.some((p) => p.reason === 'Detected during execution');
  if ($('discovered').hidden !== undiscovered) $('discovered').hidden = undiscovered;
  // Keep the latest state in memory; collapsed details catch up when opened.
  if (!$('progress-items').open) return;
  const container = $('progress-rows');
  const rows = new Map([...container.children].map((node) => [node.dataset.package, node]));
  const notes = operationPackageNotes(progressPackages);
  for (const p of progressPackages) {
    let row = rows.get(p.id);
    if (!row) {
      row = document.createElement('div');
      row.className = 'download-item';
      row.dataset.package = p.id;
      row.innerHTML = `<span>${esc(p.name)}<small class="dependency-note">${esc(notes.get(p.id))}</small></span><div class="progress-track"><div class="progress-fill"></div></div><span class="download-state"></span>`;
      container.append(row);
      rows.set(p.id, row);
    }
    setProgressText(row.querySelector('.dependency-note'), notes.get(p.id));
    const text =
      updateMode === 'verifying'
        ? (['uninstall', 'cleanup', 'version-cleanup'].includes(operationKind) ? 'Verifying package registration…' : 'Verifying installed version…')
        : progressStates[p.id] || (['uninstall', 'cleanup', 'version-cleanup'].includes(operationKind) ? 'Uninstalling…' : 'Waiting for Homebrew');
    const fill = row.querySelector('.progress-fill');
    if (setProgressText(row.querySelector('.download-state'), text) || !fill.style.width) {
      row
        .querySelector('.progress-track')
        .classList.toggle(
          'indeterminate',
          !['Waiting for Homebrew', 'Awaiting verification'].includes(text)
        );
      fill.style.width = text === 'Awaiting verification' ? '100%' : '0%';
    }
  }
}
function reopenButtons(result, packageID) {
  if (!result.reopenApps) return '';
  const apps = Object.entries(result.reopenApps)
    .filter(([, app]) => app.packageID === packageID)
    .sort((a, b) => a[1].name.localeCompare(b[1].name));
  return apps.map(([token, app]) => {
    const label = 'Reopen ' + app.name;
    return `<button class="subtle-btn" data-reopen="${esc(token)}" aria-label="${esc(label)}">${apps.length === 1 ? 'Reopen' : esc(label)}</button>`;
  }).join(' ');
}
function paintResult(result) {
  const uninstall = result.operation === 'uninstall';
  const versions = result.operation === 'version-cleanup';
  if (result.recoveryID) cleanupTaskID = result.recoveryID;
  const pending = !!result.pendingCleanup;
  const recoveryTitle = result.recovered ? (pending ? 'Unfinished cleanup' : result.recoveryID ? 'Unfinished uninstall' : 'Cleanup complete') : null;
  const counts = {};
  result.packages.forEach((p) => (counts[p.outcome] = (counts[p.outcome] || 0) + 1));
  const summary = Object.entries(counts)
    .map(([type, count]) => `${count} ${type === 'attention' ? 'need attention' : type}`)
    .join(' · ');
  const issues = result.packages.filter((p) => !['updated', 'installed', 'uninstalled', 'kept', 'removed'].includes(p.outcome));
  const notices = [];
  if (result.reopenWarning) notices.push(result.reopenWarning);
  if (!result.verified) notices.push(uninstall ? 'Package registrations could not be checked.' : 'Installed versions could not be checked.');
  if (result.refreshError) notices.push('Inventory refresh failed; use Refresh to try again.');
  $('operation').innerHTML =
    `<section class="operation">${notices.length ? `<p role="status">${notices.map(esc).join(' ')}</p>` : ''}${result.commandWarning ? `<p role="status">${esc(result.commandWarning)}</p>` : ''}${result.recoveryError ? `<p role="status">${esc(result.recoveryError)}</p>` : ''}${result.recovered ? '<p>Current Homebrew registrations checked. Nothing has resumed automatically.</p>' : ''}${result.recoveryID ? `<div class="dialog-actions recovery-actions">${pending ? '<button class="subtle-btn" id="retry-cleanup">Retry cleanup</button>' : ''}<button class="subtle-btn" id="discard-cleanup">Discard pending cleanup</button></div>${pending ? '<p>Remaining dependencies are checked again before removal. The task stays saved if the app closes.</p>' : ''}` : ''}${issues.length ? `<div class="issues">${issues.map((p) => `<div class="issue-item"><div><strong>${esc(p.name)}</strong><p>${esc(p.message)}</p></div>${!uninstall || (!pending && p.id === result.packages[0].id && p.actualVersion !== 'Not installed') ? `<button class="subtle-btn" data-retry="${esc(p.id)}">Retry</button>` : ''}</div>`).join('')}</div>` : ''}<details><summary>All results · ${result.packages.length}</summary><ul class="result-list bounded-list">${result.packages.map((p) => `<li>${esc(p.name)}<span>${esc(p.message)}<small class="dependency-note">${versions ? 'Version' : uninstall ? 'Registration' : 'Installed'}: ${esc(p.actualVersion)}</small>${reopenButtons(result, p.id)}</span></li>`).join('')}</ul></details><details id="result-log"><summary>Show activity</summary><pre></pre></details>${issues.length && result.command ? '<div class="dialog-actions"><button class="subtle-btn" id="terminal-help">View Terminal command</button></div>' : ''}</section>`;
  renderOperationSummary(versions ? 'VERSION CLEANUP RESULTS' : uninstall ? 'UNINSTALL RESULTS' : 'UPDATE RESULTS', recoveryTitle || summary, false);
  for (const button of document.querySelectorAll('[data-reopen]')) {
    button.onclick = () => postUpdate({
      action: 'reopenUpdatedApp', token: button.dataset.reopen, resultID: result.requestID
    });
  }
  const log = $('result-log');
  let activityRendered = false;
  log.ontoggle = () => {
    if (!log.open || activityRendered) return;
    log.querySelector('pre').textContent =
      (result.details || '') + (result.refreshError ? '\n' + result.refreshError : '');
    activityRendered = true;
  };
  if ($('retry-cleanup')) $('retry-cleanup').onclick = () => checkCleanup($('retry-cleanup'));
  if ($('discard-cleanup')) $('discard-cleanup').onclick = () => confirmDiscardCleanup($('discard-cleanup'));
  $('dismiss').onclick = () => {
    const view = captureInventoryView();
    previousResult = null;
    postUpdate({ action: 'dismissResults' });
    requestedKeys = [];
    activeRequest = null;
    $('operation').replaceChildren();
    clearOperationSummary();
    setUpdateMode('ready');
    restoreInventoryView(view);
  };
  document.querySelectorAll('[data-retry]').forEach(
    (button) =>
      (button.onclick = () => {
        const item = allPackages.find((p) => key(p) === button.dataset.retry && (uninstall ? p.id === result.packages[0].id : p.availableVersion));
        checkChanges(item ? [key(item)] : result.retryKeys || requestedKeys, button, versions ? 'version-cleanup' : uninstall ? 'uninstall' : 'update');
      })
  );
  if ($('terminal-help'))
    $('terminal-help').onclick = () =>
      showNotice(
        'Continue in Terminal',
        'Review the activity above. If administrator permission is required, run this command in Terminal, then return and refresh.',
        result.command
      );
}
window.receiveUpdate = function (event) {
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
      if (updateMode === 'check-failed' && retryUpdateToken) {
        $('confirm-copy').textContent = event.message;
        $('quit-update-apps').disabled = true;
      }
      break;
    case 'error':
      clearProgressData();
      if (['checking', 'trusting', 'discarding', 'confirming', 'check-failed'].includes(updateMode)) {
        showCheckError(event.message, event.runningApps, event.retryUpdateToken);
        break;
      }
      updatePlan = null;
      activeRequest = null;
      setUpdateMode(previousResult ? 'result' : 'ready');
      if (previousResult) paintResult(previousResult);
      else {
        clearOperationSummary();
        $('operation').innerHTML =
          `<section class="operation"><div class="eyebrow">${operationKind === 'uninstall' ? 'UNINSTALL UNAVAILABLE' : 'UPDATE UNAVAILABLE'}</div><h3>Could not complete the operation</h3><p>Review the details and try again.</p><details open><summary>Details</summary><pre>${esc(event.message)}</pre></details><div class="dialog-actions"><button class="subtle-btn" id="retry-check">Retry check</button></div></section>`;
      }
      if ($('retry-check'))
        $('retry-check').onclick = () => retryOperation($('retry-check'));
      if (previousResult) showNotice(operationKind === 'uninstall' ? 'Could not uninstall package' : 'Could not check updates', event.message);
      finishNotice();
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
function finishNotice() {
  if ($('notice').open && $('notice').dataset.kind === 'update-quit') $('notice').close();
  if ($('notice').open && $('notice').dataset.kind === 'exit') {
    $('notice-title').textContent = 'Operation finished';
    $('notice-copy').textContent =
      'Homebrew is no longer running. You can close BrewPeek or review the results.';
  }
}

function checkCleanup(trigger = document.activeElement) {
  if (!cleanupTaskID || updateBusy() || inventoryRefreshState !== 'idle') return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  operationKind = 'cleanup'; requestedKeys = [];
  activeRequest = crypto.randomUUID();
  showChecking('Checking remaining dependencies…');
  postUpdate({action: 'prepareCleanup', recoveryID: cleanupTaskID, requestID: activeRequest});
}
function confirmDiscardCleanup(trigger) {
  if (!cleanupTaskID || updateBusy()) return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  operationKind = 'cleanup-discard';
  updatePlan = {token: cleanupTaskID};
  setUpdateMode('confirming'); setConfirmState('confirming');
  $('confirm-title').textContent = 'Discard pending cleanup?';
  $('confirm-copy').textContent = 'This removes the saved cleanup task. Installed packages stay on this Mac.';
  document.querySelector('.confirm-scroll').hidden = true;
  document.querySelector('.confirm-bottom > p').hidden = true;
  $('start').textContent = 'Discard task';
  $('confirm-title').focus({preventScroll: true});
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
        : event.plan.packages.filter((p) => p.reason === 'Selected').map((p) => p.id);
    } else if (event.kind === 'result') {
      operationKind = event.operation || 'update';
      requestedKeys = event.retryKeys || [];
    }
    window.receiveUpdate(event);
  }
};
