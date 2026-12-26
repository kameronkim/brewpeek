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

function canEnqueue() {
  if (queueNeedsRefresh || quitScheduled) return false;
  if (updateMode === 'result') return queuedUpdates.size > 0 && !packageActionsUnavailable();
  return updateMode === 'running' && currentRequest.kind === 'update' && Boolean(currentRequest.id) &&
    progressPackages.length > 0;
}

function actionKind(p) {
  if (runningUpdates.has(key(p))) return 'working';
  if (queuedUpdates.has(key(p))) return 'queued';
  if (!p.availableVersion) return 'inspect';
  return canEnqueue() ? 'enqueue' : 'update';
}

function packageAction(p, inDetail = false) {
  const id = key(p);
  const kind = actionKind(p);
  if (kind === 'working') return '<span class="working"><i class="pulse"></i>Updating</span>';
  if (kind === 'queued') return dequeueButton(id, p.name);
  if (kind === 'inspect') return inDetail ? '' : '<button class="subtle-btn inspect">Details</button>';
  const disabled = kind === 'update' && (packageActionsUnavailable() || queuedUpdates.size);
  const label = kind === 'enqueue' ? 'Queue' : 'Update';
  return `<button class="update-btn row-update ${kind}" data-${kind}="${esc(id)}"
    aria-label="${label} ${esc(p.name)}"${disabled ? ' disabled' : ''}>${label}</button>`;
}

function dequeueButton(id, name) {
  const locked = updateBusy() && !canEnqueue();
  return `<button class="queued" data-dequeue="${esc(id)}" aria-label="Remove ${esc(name)} from queue"
    title="Remove from queue"${locked ? ' disabled' : ''}>Queued ×</button>`;
}

function queueAction(event) {
  const button = event.target.closest('[data-enqueue], [data-dequeue]');
  if (!button || button.disabled) return;
  const add = button.hasAttribute('data-enqueue');
  if ((add || updateBusy()) && !canEnqueue()) return;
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
  if (changed) syncQueueActions();
}

// Keep controls mounted when only their enabled state changes (e.g. during refresh).
function syncQueueActions() {
  for (const cell of document.querySelectorAll('.package-row .action')) {
    const p = packagesByID.get(cell.parentElement.dataset.key);
    if (p && !cell.firstElementChild.classList.contains(actionKind(p))) {
      cell.innerHTML = packageAction(p);
    }
  }
  if (inspector.open) {
    const p = packagesByID.get(inspector.dataset.key);
    if (p && inspector.dataset.action !== actionKind(p)) refreshDetailActions(p);
  }
  const locked = updateBusy() && !canEnqueue();
  for (const button of document.querySelectorAll('[data-dequeue]')) button.disabled = locked;

  const review = $('queue-review');
  if (!review) return;
  const hasQueue = queuedUpdates.size > 0;
  const running = !!$('processed');
  review.hidden = !hasQueue;
  const stale = queueNeedsRefresh || inventoryRefreshState === 'failed';
  review.disabled = running || (stale ? $('refresh').disabled : packageActionsUnavailable());
  review.textContent = running ? `${queuedUpdates.size} queued` :
    stale ? 'Refresh to review' : `Review ${queuedUpdates.size} update${queuedUpdates.size === 1 ? '' : 's'}`;
  if ($('dismiss')) $('dismiss').hidden = hasQueue;
  const list = $('queue-list');
  list.hidden = !hasQueue;
  if (list.dataset.revision === String(queueRevision)) return;
  list.dataset.revision = queueRevision;
  list.innerHTML = !hasQueue ? '' : '<h3>Queued updates</h3>' + [...queuedUpdates].map(id => {
    const p = packagesByID.get(id);
    const name = p && !duplicateNames.has(p.name) ? p.name : id;
    return `<div class="queue-item"><span>${esc(name)}</span>${dequeueButton(id, name)}</div>`;
  }).join('');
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
