let brewData;
const state = {
  query: '',
  filter: 'all',
  scope: 'direct',
  category: 'all',
  sort: 'name',
  direction: 'asc',
  type: 'all'
};
let securityReturnTab = 'all';
let allPackages = [];
let packagesByID = new Map();
let packageSearch = new Map();
let sortedPackages = null;
const $ = (id) => document.getElementById(id);
const esc = (value) =>
  String(value ?? '—').replace(
    /[&<>"']/g,
    (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]
  );
const size = (bytes) =>
  bytes == null
    ? '—'
    : bytes < 1048576
      ? (bytes / 1024).toFixed(1) + ' KiB'
      : bytes >= 1073741824
        ? (bytes / 1073741824).toFixed(2) + ' GiB'
        : (bytes / 1048576).toFixed(1) + ' MiB';
const list = (items) => (Array.isArray(items) && items.length ? items.map(esc).join('<br>') : '—');
const key = (p) => p.id || p.type + ':' + p.name;
const status = (p) => (p.type === 'cask' ? '—' : p.leaf ? 'Leaf' : 'Dependency');
const safeLink = (url) => {
  try {
    const u = new URL(url);
    return ['https:', 'http:'].includes(u.protocol)
      ? `<a href="${esc(u.href)}" target="_blank" rel="noopener noreferrer">${esc(u.href)}</a>`
      : '—';
  } catch {
    return '—';
  }
};
function highlighted(value) {
  const text = String(value ?? '—'),
    query = state.query.trim();
  if (!query) return esc(text);
  let result = '',
    offset = 0;
  const lower = text.toLowerCase(),
    q = query.toLowerCase();
  let index;
  while ((index = lower.indexOf(q, offset)) >= 0) {
    result +=
      esc(text.slice(offset, index)) +
      '<mark>' +
      esc(text.slice(index, index + query.length)) +
      '</mark>';
    offset = index + query.length;
  }
  return result + esc(text.slice(offset));
}
function isReviewTab(tab) {
  return tab !== 'all';
}
function isScopeAvailable(scope) {
  return state.type !== 'cask' || (scope !== 'leaf' && scope !== 'dependency');
}
function effectiveScope() {
  // Keep the browsing choice while a tab temporarily cannot apply it.
  return isReviewTab(state.filter) || !isScopeAvailable(state.scope) ? 'all' : state.scope;
}
function matches(p, query, scope) {
  return (
    (!query || packageSearch.get(p).includes(query) || packageNotes.get(key(p))?.toLowerCase().includes(query) ||
      formerNotes(p).some(([id, text]) => id.toLowerCase().includes(query) || text.toLowerCase().includes(query))) &&
    (state.category === 'all' || p.category === state.category) &&
    (state.filter === 'security' || state.type === 'all' || p.type === state.type) &&
    (state.filter === 'all' ||
      (state.filter === 'notes' && (packageNotes.has(key(p)) || formerNotes(p).length > 0)) ||
      (state.filter === 'updates' && Boolean(p.availableVersion)) ||
      (state.filter === 'security' && needsSecurityReview(p))) &&
    (scope === 'all' || (scope === 'direct' && p.direct === true) ||
      (scope === 'leaf' && p.type === 'formula' && p.leaf) ||
      (scope === 'dependency' && p.type === 'formula' && !p.leaf))
  );
}
const packageCollator = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });
const compactLayout = matchMedia('(max-width: 640px)');
const displayedVersion = p => p.availableVersion || p.version;

function sortPackages(sort, direction) {
  const value = sort === 'status' ? status
    : sort === 'displayedVersion' ? displayedVersion
    : p => p[sort] ?? '';
  return [...allPackages].sort((a, b) => {
    const result = packageCollator.compare(String(value(a)), String(value(b)));
    return (direction === 'asc' ? result : -result) || a.name.localeCompare(b.name);
  });
}

function syncVersionColumn() {
  $('sort').querySelector('[value="availableVersion"]').textContent = compactLayout.matches ? 'Version' : 'Available';
  if (!brewData || state.sort !== 'availableVersion') return;
  const view = captureInventoryView(1, { followSelection: true });
  render({ sortOnly: true });
  restoreInventoryView(view);
}
compactLayout.addEventListener('change', syncVersionColumn);
syncVersionColumn();

function packageDescription(p) {
  return p.type === 'cask' ? [p.displayName, p.description].filter(Boolean).join(' · ') : p.description;
}
function row(p) {
  const id = esc(key(p));
  const kind = actionKind(p);
  const note = listNote(p);
  const version = p.availableVersion;
  const selecting = isPickingUpdates();
  const identity = duplicateNames.has(p.name) ? esc(p.tap) + ' · ' : '';
  return `<tr class="package-row" data-key="${id}">
    <td><button class="package-button" ${selecting ? 'role="checkbox"' : 'aria-haspopup="dialog" aria-controls="package-detail"'} tabindex="-1">
      ${selecting ? '<span class="pick"></span>' : packageSymbol(p)}
      <span class="package-copy">
        <span class="package-title">
          <span class="package-name" title="${esc(p.name)}">${highlighted(p.name)}</span>
          ${p.deprecated === true ? '<span class="deprecated-label" title="Deprecated">DEPRECATED</span>' : ''}
          ${needsSecurityReview(p) ? securityBadge : ''}
        </span>
        <span class="secondary">${identity}<span class="description${note ? ' personal-note' : ''}">${highlighted(note || packageDescription(p))}</span></span>
      </span>
    </button></td>
    <td class="installed"><span title="${esc(p.version)}">${esc(p.version)}</span></td>
    <td class="available"><span class="${version ? 'offer' : ''}" title="${esc(displayedVersion(p))}">${version ? esc(version) : `<span class="current">${esc(p.version)}</span><span class="dash">—</span>`}</span></td>
    <td class="action" data-action="${kind}">${packageAction(p, kind)}</td>
  </tr>`;
}
let duplicateNames = new Set();

function countLabel(count, total) {
  return count === total ? `${count} total` : `${count} of ${total}`;
}
function packageHeadings() {
  const headings = [
    ['name', 'Package'], ['version', 'Installed'],
    ['availableVersion', '<span class="available-heading">Available</span><span class="current">Version</span>']
  ];
  return headings.map(([id, label]) => {
    const active = state.sort === id;
    const ascending = state.direction === 'asc';
    const order = active ? (ascending ? 'ascending' : 'descending') : 'none';
    const selectAll = isPickingUpdates() && id === 'name'
      ? '<input id="pick-all" type="checkbox" aria-label="Select all visible updates" title="Select all visible updates (⌘A)">' : '';
    return `<th scope="col" aria-sort="${order}">${selectAll}<button data-sort="${id}">${label}${active ? (ascending ? ' ↑' : ' ↓') : ''}</button></th>`;
  }).join('') + '<th scope="col">Action</th>';
}

function packageTable(items) {
  return `<table class="package-table" aria-label="Installed packages">
    <thead><tr>${packageHeadings()}</tr></thead>
    <tbody>${items.map(row).join('')}</tbody>
  </table>`;
}

function refreshInventoryControls() {
  refreshSecurityFilter();
  const active = [
    state.type !== 'all' && !$('package-type').hidden,
    state.category !== 'all',
    !$('scope-picker').hidden && effectiveScope() !== 'direct',
    state.sort !== 'name' || state.direction !== 'asc'
  ].filter(Boolean).length;
  $('filter-count').textContent = active || '';
  syncActionAvailability({ rowsRendered: true });
}
let visiblePackages = [];
let pendingSearch = false;
const searchQueue = new MessageChannel();
function applySearch(changedNoteID) {
  pendingSearch = false;
  renderPackageList({ searchOnly: true, changedNoteID });
}
searchQueue.port1.onmessage = () => { if (pendingSearch) applySearch(); };

function render({ sortOnly = false } = {}) {
  // A queued search still needs to update row membership and highlights.
  const reuseRows = sortOnly && !pendingSearch;
  pendingSearch = false;
  syncScopePicker();
  $('package-type').hidden = state.filter === 'security';
  $('package-type').value = state.type;
  $('sort').value = state.sort;
  $('direction').textContent = state.direction === 'asc' ? '↑' : '↓';
  $('manage-notes').hidden = state.filter !== 'notes';
  refreshNoteCount();
  renderPackageList({ reuseRows });
  refreshInventoryControls();
}
function sameVisiblePackages(items) {
  return items.length === visiblePackages.length && items.every((p, i) => p === visiblePackages[i]);
}
function reorderPackageRows(items) {
  const table = $('package-list').querySelector('.package-table');
  if (!table || items.length !== visiblePackages.length) return false;
  if (!sameVisiblePackages(items)) {
    const body = table.tBodies[0];
    const rows = new Map(Array.from(body.children, (row, i) => [visiblePackages[i], row]));
    const ordered = items.map(p => rows.get(p));
    if (ordered.includes(undefined)) return false;
    body.replaceChildren(...ordered);
    visiblePackages = items;
  }
  table.tHead.rows[0].innerHTML = packageHeadings();
  return true;
}

function renderPackageList({ searchOnly = false, changedNoteID, reuseRows = false } = {}) {
  const column = state.sort === 'availableVersion' && compactLayout.matches ? 'displayedVersion' : state.sort;
  const order = column + ':' + state.direction;
  if (sortedPackages?.order !== order) {
    sortedPackages = { order, items: sortPackages(column, state.direction) };
  }
  const query = state.query.trim().toLowerCase();
  const scope = effectiveScope();
  const filtered = sortedPackages.items.filter((p) => matches(p, query, scope));
  if (searchOnly && filtered.length && sameVisiblePackages(filtered)) {
    if (changedNoteID) return patchPackageNote(changedNoteID);
    if (!selectedPackageID) syncListSelection();
    // Only search highlighting changes when the same rows remain in the same order.
    for (const label of $('packages').querySelectorAll('.package-name, .description')) {
      const text = label.textContent;
      if (label.firstElementChild || (query && text.toLowerCase().includes(query)))
        label.innerHTML = highlighted(text);
    }
    return;
  }
  if (reuseRows && reorderPackageRows(filtered)) return;
  visiblePackages = filtered;
  const allMatchCount = scope === 'direct' && query && !filtered.length
    ? allPackages.filter((p) => matches(p, query, 'all')).length
    : 0;
  const checking = waitingForSecurityRows();
  $('package-list').innerHTML = checking
    ? '<p class="empty" role="status">Checking formulae…</p>'
    : allMatchCount
    ? `<p class="empty scope-empty">No matching direct installs.
         <button type="button" class="subtle-btn" id="show-all-matches">Show ${allMatchCount} ${allMatchCount === 1 ? 'match' : 'matches'} in all installs</button></p>`
    : filtered.length ? packageTable(filtered)
    : `<p class="empty">${emptyListMessage()}</p>`;
  syncListSelection();
  if (searchOnly && isPickingUpdates()) syncUpdateSelection();
  $('results').textContent =
    checking ? '' : filtered.length === 0 ? 'No results' : countLabel(filtered.length, allPackages.length);
  document
    .querySelectorAll('[data-filter]')
    .forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.filter === state.filter)));
}
function sortBy(col, trigger) {
  const view = captureInventoryView(1, { followSelection: true, trigger });
  state.direction = state.sort === col && state.direction === 'asc' ? 'desc' : 'asc';
  state.sort = col;
  render({ sortOnly: true });
  restoreInventoryView(view);
}
function refreshNoteCount() {
  const count = allPackages.filter(p => packageNotes.has(key(p)) || formerNotes(p).length).length;
  $('notes-filter').innerHTML = `Notes <b>${count}</b>`;
}

function emptyListMessage() {
  if (state.filter !== 'notes') return 'No matching packages.';
  if (notesLoadFailed) return 'Could not load notes. Open Manage notes to retry.';
  if (!notesReady) return 'Loading notes…';
  return packageNotes.size ? 'No matching installed packages. Open Manage notes to see all saved notes.' : 'No saved notes.';
}

function renderOverview() {
  const env = brewData.environment;
  const leafCount = brewData.formulae.filter((p) => p.leaf).length;
  const directCount = brewData.formulae.filter((p) => p.direct).length;
  const fraction = allPackages.length ? brewData.formulae.length / allPackages.length : 0;
  $('overview').innerHTML = `<span><b>${allPackages.length}</b> Installed</span>
    <i aria-hidden="true" style="--ratio: ${fraction * 100}%"></i>
    <span><b>${brewData.formulae.length}</b> Formulae</span><span><b>${brewData.casks.length}</b> Casks</span>`;
  $('overview-note').innerHTML = `<b>${size(env.cellarSize)}</b> Cellar`;
  $('library-filter').innerHTML = `Library <b>${allPackages.length}</b>`;
  for (const cat of [...new Set(allPackages.map((p) => p.category))].sort()) {
    const option = document.createElement('option');
    option.value = cat;
    option.textContent = cat;
    $('category').append(option);
  }
  $('environment-taps').hidden = brewData.taps.length === 0;
  $('tap-count').textContent = String(brewData.taps.length);
  $('taps-list').innerHTML = brewData.taps.map((t) => `<p>${esc(t)}</p>`).join('');
  $('env').innerHTML = [
    ['Direct formulae', directCount],
    ['Leaves', leafCount],
    ['Homebrew Prefix', env.prefix],
    ['Homebrew Version', env.brewVersion],
    ['Architecture', env.architecture],
    ['macOS', env.macOS && env.build ? `${env.macOS} (${env.build})` : env.macOS],
    ['Cellar size', size(env.cellarSize)],
    ['Caskroom size', size(env.caskSize)]
  ]
    .map(([k, v]) => `<div><dt>${esc(k)}</dt><dd>${esc(v)}</dd></div>`)
    .join('');
}
$('refresh').addEventListener('click', () => {
  if (canRefreshInventory()) window.webkit.messageHandlers.refreshInventory.postMessage(null);
});
$('search').addEventListener('input', (event) => {
  resetListPosition();
  state.query = event.target.value;
  // Yield on large tables so queued input can share the latest search.
  if (visiblePackages.length >= 250) {
    if (!pendingSearch) {
      pendingSearch = true;
      searchQueue.port2.postMessage(null);
    }
  } else {
    applySearch();
  }
});
// Native select changes have no click count. Preserve focus for keyboard adjustments.
const filterControls = {
  type: $('package-type'), category: $('category'), scope: $('scope-picker'), sort: $('sort')
};
for (const [field, control] of Object.entries(filterControls)) {
  // A macOS picker may dismiss without sending click or change for the same value.
  control.onpointerdown = control.onmousedown = () => control.classList.add('pointer-picker');
  control.onblur = () => control.classList.remove('pointer-picker');
  const returnToList = () => {
    if (control.classList.contains('pointer-picker')) focusPackageList();
  };
  control.onclick = returnToList;
  control.onchange = () => {
    if (field === 'sort') sortBy(control.value, control);
    else {
      state[field] = control.value;
      resetListPosition();
      render();
    }
    returnToList();
  };
}
$('direction').onclick = event => {
  sortBy(state.sort, $('direction'));
  if (event.detail) focusPackageList();
};
$('packages').addEventListener('click', (event) => {
  const reveal = event.target.closest('[data-reveal]');
  if (reveal) {
    const id = inspector.dataset.key;
    window.webkit.messageHandlers.revealPackage.postMessage({
      snapshotID: brewData.snapshotID, id, kind: reveal.dataset.reveal, index: Number(reveal.dataset.index)
    });
    return;
  }
  if (event.target.closest('#show-all-matches')) {
    state.scope = 'all';
    render();
    if (event.detail) focusPackageList();
    else ($('scope-picker').offsetWidth ? $('scope-picker') : $('filters-button')).focus({ preventScroll: true });
    return;
  }
  const sorting = event.target.closest('[data-sort]');
  if (sorting) {
    sortBy(sorting.dataset.sort, sorting);
    if (event.detail) focusPackageList();
    return;
  }
  const tr = event.target.closest('.package-row');
  if (!tr) return;
  openPackage(tr.dataset.key);
});
window.setInventory = function (data, {
  preserveView = true, retainSecurity = true, relaunchView, refreshState, queue
} = {}) {
  // Native refreshes supply the state before rendering. Operation snapshots keep the current state.
  const cached = refreshState !== undefined && refreshState !== 'idle';
  if (refreshState !== undefined) inventoryRefreshState = refreshState;
  const sameInstallation = brewData?.environment?.prefix === data.environment.prefix;
  const previousPackages = retainSecurity && !cached && sameInstallation &&
    brewData?.snapshotID && data.snapshotID && data.snapshotID !== brewData.snapshotID ? packagesByID : null;
  allPackages = [...data.formulae, ...data.casks];
  duplicateNames = new Set();
  const seenNames = new Set();
  for (const p of allPackages) {
    if (seenNames.has(p.name)) duplicateNames.add(p.name);
    seenNames.add(p.name);
  }
  const initial = !brewData;
  const restoring = initial && relaunchView;
  const view = restoring ? applyRelaunchView(relaunchView) :
    preserveView ? captureInventoryView() : null;
  restoreNoteDrafts(restoring ? relaunchView.drafts : undefined, cached);
  brewData = data;
  packagesByID = new Map(allPackages.map(p => [key(p), p]));
  syncPlanRetry();
  updateSecurityFindings(data.securityCheck, previousPackages);
  // Snapshot replacement also invalidates cached metadata and package order.
  packageSearch = new Map(
    allPackages.map((p) => [
      p,
      [p.name, p.displayName, p.description, p.category, p.tap].join(' ').toLowerCase()
    ])
  );
  sortedPackages = null;
  const updates = $('updates-filter');
  const updateCount = allPackages.filter((p) => Boolean(p.availableVersion)).length;
  if (initial && !restoring && updateCount) state.filter = 'updates';
  updates.hidden = updateCount === 0;
  bulk.hidden = updates.hidden;
  $('update-actions').hidden = updates.hidden;
  updates.innerHTML = `Updates <b>${updateCount}</b>`;
  if (!updateCount) pickedUpdates = null;
  if (!updateCount && securityReturnTab === 'updates') securityReturnTab = 'all';
  if (!updateCount && state.filter === 'updates') state.filter = 'all';

  const category = $('category');
  category.innerHTML = '<option value="all">All categories</option>';
  renderOverview();
  if ([...category.options].some((o) => o.value === state.category))
    category.value = state.category;
  else {
    state.category = 'all';
    category.value = 'all';
  }
  receiveQueue(queue);
  render();
  refreshPackageDetail();
  refreshInventoryStatus();
  if (view) restoreInventoryView(view);
  if (restoring) {
    const id = relaunchView.expanded?.[0] ?? (relaunchView.expanded ? null : noteDrafts.keys().next().value);
    if (id) openPackage(id);
  }
  renderNotesLibrary();
};
