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
function syncUpdateRetryButtons() {
  const buttons = document.querySelectorAll('[data-update-retry]');
  if (!buttons.length) return;
  const available = new Set(allPackages.filter((p) => p.availableVersion).map(key));
  for (const button of buttons) button.hidden = !available.has(button.dataset.retry);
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
  const identities = operationPackageNotes(result.packages, { includeReason: false });
  function resultName(p) {
    const identity = identities.get(p.id);
    return esc(p.name) + (identity ? `<small class="dependency-note">${esc(identity)}</small>` : '');
  }
  function retryButton(p) {
    let target = p.id;
    if (versions) target = result.retryKeys?.[0];
    if (!target || (uninstall && (pending || target !== result.packages[0].id || p.actualVersion === 'Not installed'))) return '';
    return `<button class="subtle-btn" data-retry="${esc(target)}"${!versions && !uninstall ? ' data-update-retry' : ''}>Retry</button>`;
  }
  function issueRow(p) {
    return `<div class="issue-item"><div><strong>${resultName(p)}</strong><p>${esc(p.message)}</p></div>${retryButton(p)}</div>`;
  }
  const versionLabel = versions ? 'Version' : uninstall ? 'Registration' : 'Installed';
  function resultRow(p) {
    return `<li><div>${resultName(p)}</div><span>${esc(p.message)}<small class="dependency-note">${versionLabel}: ${esc(p.actualVersion)}</small>${reopenButtons(result, p.id)}</span></li>`;
  }
  const notices = [];
  if (result.reopenWarning) notices.push(result.reopenWarning);
  if (!result.verified) notices.push(uninstall ? 'Package registrations could not be checked.' : 'Installed versions could not be checked.');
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
    <details><summary>All results · ${result.packages.length}</summary><ul class="result-list bounded-list">${result.packages.map(resultRow).join('')}</ul></details>
    <details id="result-log"><summary>Show activity</summary><pre></pre></details>
    ${issues.length && result.command ? '<div class="dialog-actions"><button class="subtle-btn" id="terminal-help">View Terminal command</button></div>' : ''}
  </section>`;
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
  syncUpdateRetryButtons();
  for (const button of $('operation').querySelectorAll('[data-retry]')) {
    button.onclick = () => {
      if (!button.hidden) checkChanges([button.dataset.retry], button,
        versions ? 'version-cleanup' : uninstall ? 'uninstall' : 'update');
    };
  }
  if ($('terminal-help'))
    $('terminal-help').onclick = () =>
      showNotice(
        'Continue in Terminal',
        'Review the activity above. If administrator permission is required, run this command in Terminal, then return and refresh.',
        result.command
      );
}
