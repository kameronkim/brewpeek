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
  syncQueueSummary();
  updateOperationSummaryHeight();
}

function isRemovalOperation(kind) {
  return ['uninstall', 'cleanup', 'version-cleanup'].includes(kind);
}

const activityByteLimit = 1_000_000;
const activityEncoder = new TextEncoder();
const activityDecoder = new TextDecoder();
let paintedActivityCount = 0;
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
    paintedActivityCount = 0;
  }
  activityDirty = true;
}
function paintActivity() {
  const log = $('activity-log');
  if (!activityDirty || !log || !$('progress-log').open) return;
  const bottom = log.scrollHeight - log.scrollTop - log.clientHeight < 30;
  if (paintedActivityCount) {
    log.append('\n' + activity.slice(paintedActivityCount).join('\n'));
  } else {
    log.textContent = activity.join('\n');
  }
  paintedActivityCount = activity.length;
  activityDirty = false;
  if (bottom) log.scrollTop = log.scrollHeight;
}
function clearProgressData() {
  paintedActivityCount = 0;
  activity = [];
  activitySizes = [];
  activityBytes = 0;
  activityDirty = false;
  quitScheduled = false;
  runningUpdates.clear();
  progressPackages = [];
  progressStates = {};
  processedPackages = 0;
}
function beginProgress(plan) {
  previousResult = null;
  currentRequest.kind = plan.operation || 'update';
  clearProgressData();
  progressPackages = currentRequest.kind === 'version-cleanup'
    ? plan.packages.map(p => ({ ...p, name: p.name + ' ' + p.version }))
    : plan.packages;
  updateRunningPackages(progressPackages);
  setUpdateMode('running');
  const config = operationConfig[currentRequest.kind];
  $('operation').innerHTML =
    `<section class="operation" data-operation="${currentRequest.kind}"><p id="operation-copy"${config.progressCopy ? '' : ' hidden'}>${config.progressCopy || ''}</p><div class="progress-track"><div class="progress-fill" id="overall-fill"></div></div><p id="discovered" hidden>Additional related changes detected. The total includes these packages.</p><details id="progress-items"><summary id="progress-count"></summary><div class="bounded-list" id="progress-rows"></div></details><details id="progress-log"><summary>Show activity</summary><pre id="activity-log"></pre></details></section>`;
  const title = currentRequest.kind === 'uninstall' ? `Uninstalling ${plan.packages[0].name}` :
    currentRequest.kind === 'update' && currentRequest.keys.length === 1 && packagesByID.has(currentRequest.keys[0])
      ? `Updating ${packagesByID.get(currentRequest.keys[0]).name}` : config.progressTitle;
  renderOperationSummary(config.phase, title, true);
  if (currentRequest.kind === 'update') {
    const status = document.createElement('div');
    status.id = 'quit-status';
    status.hidden = true;
    status.innerHTML = '<span>Will quit when finished</span><button class="subtle-btn" aria-label="Cancel scheduled quit">Cancel</button>';
    status.querySelector('button').onclick = () => postUpdate({ action: 'cancelScheduledQuit', requestID: currentRequest.id });
    $('operation-copy').after(status);
  }
  $('progress-items').ontoggle = () => paintProgress();
  $('progress-log').ontoggle = paintActivity;
  paintProgress(0);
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
        ? (isRemovalOperation(currentRequest.kind) ? 'Verifying package registration…' : 'Verifying installed version…')
        : progressStates[p.id] || (isRemovalOperation(currentRequest.kind) ? 'Uninstalling…' : 'Waiting for Homebrew');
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
function showVerification() {
  setUpdateMode('verifying');
  $('operation-heading').textContent = 'VERIFYING RESULTS';
  $('operation-title').textContent = isRemovalOperation(currentRequest.kind) ? 'Checking package registrations' : 'Checking installed versions';
  $('operation-copy').hidden = false;
  $('operation-copy').textContent = isRemovalOperation(currentRequest.kind) ? 'Confirming removal before reporting success.' : 'Confirming actual versions before reporting success.';
  paintProgress();
}

function showInventoryRefresh() {
  setUpdateMode('refreshingInventory');
  $('operation-heading').textContent = 'PACKAGE OPERATION FINISHED';
  $('operation-title').textContent = 'Refreshing inventory…';
  $('operation-copy').hidden = true;
  $('processed').hidden = true;
  $('overall-fill').parentElement.hidden = true;
  $('discovered').hidden = true;
  $('progress-items').hidden = true;
  $('operation-view').textContent = 'View activity';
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
  const failure = result.executionError;
  const failureOnly = failure && result.packages.length === 0;
  const uninstall = result.operation === 'uninstall';
  const versions = result.operation === 'version-cleanup';
  const pending = !!result.pendingCleanup;
  const recoveryTitle = result.recovered ? (pending ? 'Unfinished cleanup' : result.recoveryID ? 'Unfinished uninstall' : 'Cleanup complete') : null;
  const counts = {};
  result.packages.forEach((p) => (counts[p.outcome] = (counts[p.outcome] || 0) + 1));
  const summary = Object.entries(counts)
    .map(([type, count]) => `${count} ${type === 'attention' ? 'need attention' : type}`)
    .join(' · ');
  const issues = result.packages.filter((p) => !['updated', 'installed', 'uninstalled', 'kept', 'removed'].includes(p.outcome));
  const identities = operationPackageNotes(result.packages, { includeReason: false });
  function resultName(p) {
    const identity = identities.get(p.id);
    return esc(p.name) + (identity ? `<small class="dependency-note">${esc(identity)}</small>` : '');
  }
  function issueRow(p) {
    return `<div class="issue-item"><strong>${resultName(p)}</strong><p>${esc(p.message)}</p></div>`;
  }
  const versionLabel = versions ? 'Version' : uninstall ? 'Registration' : 'Installed';
  function resultRow(p) {
    return `<li><div>${resultName(p)}</div><span>${esc(p.message)}<small class="dependency-note">${versionLabel}: ${esc(p.actualVersion)}</small>${reopenButtons(result, p.id)}</span></li>`;
  }
  const notices = [];
  if (result.reopenWarning) notices.push(result.reopenWarning);
  if (!failure && !result.verified) notices.push(uninstall ? 'Package registrations could not be checked.' : 'Installed versions could not be checked.');
  if (result.refreshError) notices.push('Inventory refresh failed; use Refresh to try again.');
  const recoveryActions = result.recoveryID ? `
    <div class="dialog-actions recovery-actions">
      ${pending ? '<button class="subtle-btn" id="retry-cleanup">Retry cleanup</button>' : ''}
      <button class="subtle-btn" id="discard-cleanup">Discard pending cleanup</button>
    </div>
    ${pending ? '<p>Remaining dependencies are checked again before removal. The task stays saved if the app closes.</p>' : ''}` : '';
  $('operation').innerHTML = `<section class="operation">
    ${notices.length ? `<p role="status">${notices.map(esc).join(' ')}</p>` : ''}
    ${result.commandWarning ? `<p role="status">${esc(result.commandWarning)}</p>` : ''}
    ${result.recoveryError ? `<p role="status">${esc(result.recoveryError)}</p>` : ''}
    ${result.recovered ? '<p>Current Homebrew registrations checked. Nothing has resumed automatically.</p>' : ''}
    ${recoveryActions}
    ${issues.length ? `<div class="issues">${issues.map(issueRow).join('')}</div>` : ''}
    ${failure ? `<details open><summary>${failureOnly ? 'Details' : 'Previous operation failed'}</summary><pre>${esc(failure)}</pre></details>` : ''}
    ${!failureOnly ? `
      <details><summary>All results · ${result.packages.length}</summary><ul class="result-list bounded-list">${result.packages.map(resultRow).join('')}</ul></details>
      <details id="result-log"><summary>Show activity</summary><pre></pre></details>` : ''}
    ${issues.length && result.command ? '<div class="dialog-actions"><button class="subtle-btn" id="terminal-help">View Terminal command</button></div>' : ''}
  </section>`;
  if (failureOnly) renderOperationSummary('OPERATION FAILED', 'Could not complete the operation', false);
  else renderOperationSummary(versions ? 'VERSION CLEANUP RESULTS' : uninstall ? 'UNINSTALL RESULTS' : 'UPDATE RESULTS', recoveryTitle || summary, false);
  for (const button of document.querySelectorAll('[data-reopen]')) {
    button.onclick = () => postUpdate({
      action: 'reopenUpdatedApp', token: button.dataset.reopen, resultID: result.requestID
    });
  }
  const log = $('result-log');
  if (log) log.ontoggle = () => {
    if (!log.open) return;
    log.querySelector('pre').textContent =
      (result.details || '') + (result.refreshError ? '\n' + result.refreshError : '');
    log.ontoggle = null;
  };
  if ($('retry-cleanup')) $('retry-cleanup').onclick = () => reviewCleanup('cleanup', $('retry-cleanup'), result.recoveryID);
  if ($('discard-cleanup')) $('discard-cleanup').onclick = () => reviewCleanup('cleanup-discard', $('discard-cleanup'), result.recoveryID);
  $('dismiss').onclick = () => {
    const view = captureInventoryView();
    previousResult = null;
    postUpdate({ action: 'dismissResults', resultID: result.resultID });
    $('operation').replaceChildren();
    clearOperationSummary();
    if (updateMode === 'result') setUpdateMode('ready');
    restoreInventoryView(view);
  };
  if ($('terminal-help'))
    $('terminal-help').onclick = () =>
      showNotice(
        'Continue in Terminal',
        'Review the activity above. If administrator permission is required, run this command in Terminal, then return and refresh.',
        result.command
      );
}
