// Swift owns pending IDs. The web view can request a change or review, never approve it implicitly.
let queueRevision = -1;
let queuedUpdates = new Set();
let queueNeedsRefresh = false;
let quitScheduled = false;
const runningUpdates = new Set();

function receiveQueue(queue) {
  if (!queue || !Number.isSafeInteger(queue.revision) || queue.revision <= queueRevision) return;
  queueRevision = queue.revision;
  queuedUpdates = new Set(queue.keys);
  queueNeedsRefresh = Boolean(queue.needsRefresh);
}

function showsQueueAction() {
  if (queueNeedsRefresh || quitScheduled) return false;
  if (updateMode === 'result') return queuedUpdates.size > 0 && inventoryRefreshState !== 'failed';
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
  if (runningUpdates.has(key(p))) return 'working';
  if (queuedUpdates.has(key(p))) return 'queued';
  if (!p.availableVersion) return 'inspect';
  return showsQueueAction() ? 'enqueue' : 'update';
}

function packageAction(p, kind, inDetail = false) {
  const id = key(p);
  if (kind === 'working') return '<span class="working"><i class="pulse"></i>Updating</span>';
  if (kind === 'queued') {
    if (!inDetail && isPickingUpdates()) return '<span class="queued">Queued</span>';
    return dequeueButton(id, p.name);
  }
  if (kind === 'inspect') return inDetail ? '' : '<button class="subtle-btn inspect">Details</button>';
  const enqueue = kind === 'enqueue';
  const disabled = enqueue ? ` aria-disabled="${!canEnqueue()}"` : packageChangesBlocked() ? ' disabled' : '';
  const label = enqueue ? 'Queue' : 'Update';
  return `<button class="update-btn row-update ${kind}" data-${kind}="${esc(id)}"
    aria-label="${label} ${esc(p.name)}"${disabled}>${label}</button>`;
}

function dequeueButton(id, name) {
  const locked = dequeueLocked();
  return `<button class="queued" data-dequeue="${esc(id)}" aria-label="Remove ${esc(name)} from queue"
    title="Remove from queue"${locked ? ' disabled' : ''}>Queued ×</button>`;
}

function queueAction(event) {
  const button = event.target.closest('[data-enqueue], [data-dequeue]');
  if (!button || button.disabled) return;
  const add = button.hasAttribute('data-enqueue');
  if (add ? !canEnqueue() : dequeueLocked()) return;
  const message = { action: add ? 'enqueueUpdate' : 'dequeueUpdate', key: button.dataset.enqueue || button.dataset.dequeue };
  if (updateMode === 'running') message.owner = currentRequest.id;
  postUpdate(message);
}

function updateRunningPackages(packages) {
  if (currentRequest.kind !== 'update') return;
  let changed = false;
  for (const p of packages) {
    if (runningUpdates.has(p.id)) continue;
    runningUpdates.add(p.id);
    changed = true;
  }
  return changed;
}

// Keep controls mounted when only their enabled state changes (e.g. during refresh).
function syncQueueActions() {
  const focus = document.activeElement.closest('.action, .detail-actions') ? captureInventoryFocus() : null;
  for (const cell of document.querySelectorAll('.package-row .action')) {
    const p = packagesByID.get(cell.parentElement.dataset.key);
    if (!p) continue;
    const kind = actionKind(p);
    if (cell.dataset.action !== kind) {
      cell.dataset.action = kind;
      cell.innerHTML = packageAction(p, kind);
    }
  }
  if (inspector.open) {
    const p = packagesByID.get(inspector.dataset.key);
    if (p && inspector.dataset.action !== actionKind(p)) refreshDetailActions(p);
  }
  const blocked = packageChangesBlocked();
  for (const button of document.querySelectorAll('[data-update], [data-uninstall], [data-version-cleanup]')) {
    button.disabled = blocked;
  }
  // A native disabled button cannot regain focus when refresh replaces its row.
  const unavailable = String(!canEnqueue());
  for (const button of document.querySelectorAll('[data-enqueue]')) {
    if (button.getAttribute('aria-disabled') !== unavailable) button.setAttribute('aria-disabled', unavailable);
  }
  const locked = dequeueLocked();
  for (const button of document.querySelectorAll('[data-dequeue]')) button.disabled = locked;

  syncUpdateSelection();
  syncQueueSummary();
  if (focus && !focus.element.isConnected) restoreInventoryFocus(focus);
}

function syncQueueSummary() {
  const review = $('queue-review');
  if (!review) return;
  // Execution logs affect presentation only. Swift reconciles the requests after verification.
  const waiting = [...queuedUpdates].filter(id => !runningUpdates.has(id));
  const hasQueue = waiting.length > 0;
  const running = !!$('processed');
  review.hidden = !hasQueue;
  const stale = queueNeedsRefresh || inventoryRefreshState === 'failed';
  review.disabled = running || (stale ? $('refresh').disabled : packageActionsUnavailable());
  review.textContent = running ? `${waiting.length} queued` :
    stale ? 'Refresh to review' : `Review ${waiting.length} update${waiting.length === 1 ? '' : 's'}`;
  if ($('dismiss')) $('dismiss').hidden = hasQueue;
  const list = $('queue-list');
  list.hidden = !hasQueue;
  const revision = JSON.stringify([queueRevision, waiting]);
  if (list.dataset.revision === revision) return;
  const focusedID = list.contains(document.activeElement) ? document.activeElement.dataset.dequeue : null;
  list.dataset.revision = revision;
  list.innerHTML = !hasQueue ? '' : '<h3>Queued updates</h3>' + waiting.map(id => {
    const p = packagesByID.get(id);
    const name = p && !duplicateNames.has(p.name) ? p.name : id;
    return `<div class="queue-item"><span>${esc(name)}</span>${dequeueButton(id, name)}</div>`;
  }).join('');
  if (focusedID) list.querySelector(`[data-dequeue="${CSS.escape(focusedID)}"]:enabled`)?.focus({ preventScroll: true });
}

function reviewQueuedUpdates() {
  if (!queuedUpdates.size || updateBusy()) return;
  if (queueNeedsRefresh || inventoryRefreshState === 'failed') {
    $('refresh').click();
    return;
  }
  checkChanges([...queuedUpdates], $('queue-review'));
}

$('queue-list').onclick = queueAction;
