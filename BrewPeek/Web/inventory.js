const toolbar = document.querySelector('.toolbar');
new ResizeObserver(() =>
  document.documentElement.style.setProperty(
    '--toolbar-height',
    `${toolbar.getBoundingClientRect().height}px`
  )
).observe(toolbar);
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
let usedByFormulaIDs = new Map();
let securityFindings = new Map();
let securityReviewCount = 0;
let lastSecurityDeliverySequence = 0;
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
function effectiveScope() {
  // Keep the browsing choice while a tab temporarily cannot apply it.
  if (isReviewTab(state.filter) ||
      (state.type === 'cask' && (state.scope === 'leaf' || state.scope === 'dependency'))) return 'all';
  return state.scope;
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
function compare(a, b) {
  const get = (p) => (state.sort === 'status' ? status(p) : (p[state.sort] ?? ''));
  const v = packageCollator.compare(String(get(a)), String(get(b)));
  return (state.direction === 'asc' ? v : -v) || a.name.localeCompare(b.name);
}
// Security findings come only from Homebrew's Formula scanner, independently of update availability.
const formulaIdentity = name => name.replace(/^homebrew\/core\//, '');
function hasMultipleInstalledVersions(p) {
  return p.type === 'formula' && new Set(p.installedVersions || []).size > 1;
}
function securityFor(p) {
  return p.type === 'formula' ? securityFindings.get(formulaIdentity(key(p).slice(8))) : null;
}
function needsSecurityReview(p) {
  return Boolean(securityFor(p)?.vulnerabilities?.length);
}
function updateSecurityFindings(check) {
  const findings = ['succeeded', 'incomplete'].includes(check?.status) ? check.report?.findings || [] : [];
  securityFindings = new Map(findings.map(f => [formulaIdentity(f.formula), f]));
  securityReviewCount = allPackages.filter(needsSecurityReview).length;
  if (!securityReviewCount && state.filter === 'security' && check?.status !== 'checking') state.filter = securityReturnTab;
}
function securityDetail(p) {
  if (p.type !== 'formula') return '';
  const check = brewData.securityCheck;
  if (!check) return '';
  const report = check.report;
  const finding = securityFor(p);
  if (!finding?.vulnerabilities?.length) return '';
  const id = formulaIdentity(key(p).slice(8));
  const includes = names => (names || []).some(name => formulaIdentity(name) === id);
  const notes = [];
  if (report && hasMultipleInstalledVersions(p)) notes.push('Multiple versions are installed. This report does not confirm that every installed version was scanned.');
  if (includes(report?.outdated_without_sbom)) notes.push('Installed source unknown: no SBOM for this old version. Findings may reflect the current Formula recipe.');
  let content = notes.map(esc).join('<br>');
  content += `${content ? '<br><br>' : ''}Reported version: ${esc(finding.version)}`;
  for (const item of finding.vulnerabilities) {
    const url = 'https://osv.dev/vulnerability/' + encodeURIComponent(item.id);
    content += `<div class="security-entry"><strong><a href="${esc(url)}">${esc(item.id)}</a> · <span data-severity="${esc(item.severity)}">${esc(item.severity)}</span></strong></div>`;
  }
  return field('SECURITY · HOMEBREW', content, 'security');
}
function packageDescription(p) {
  return p.type === 'cask' ? [p.displayName, p.description].filter(Boolean).join(' · ') : p.description;
}
function packageSymbol(p) {
  const cask = p.type === 'cask';
  const shape = cask
    ? '<rect x="2" y="3" width="20" height="18" rx="4"/><path d="M2 9h20M6 6h2"/>'
    : '<path d="m12 1 10 5.5v11L12 23 2 17.5v-11zM2 6.5 12 12l10-5.5M12 12v11M7 4l10 5.25v4"/>';
  return `<svg class="package-symbol" viewBox="0 0 24 24" role="img" aria-label="${cask ? 'Cask' : 'Formula'}">
    <title>${cask ? 'Cask' : 'Formula'}</title>${shape}</svg>`;
}

function packageAction(p, inDetail = false) {
  if (!p.availableVersion) return inDetail ? '' : '<button class="subtle-btn inspect">Details</button>';
  return `<button class="update-btn row-update update" data-update="${esc(key(p))}"
    aria-label="Update ${esc(p.name)}"${packageActionsUnavailable() ? ' disabled' : ''}>Update</button>`;
}

function row(p) {
  const id = esc(key(p));
  const note = listNote(p);
  const version = p.availableVersion;
  const identity = duplicateNames.has(p.name) ? esc(p.tap) + ' · ' : '';
  return `<tr class="package-row" data-key="${id}">
    <td><button class="package-button" aria-haspopup="dialog" aria-controls="package-detail" tabindex="-1">
      ${packageSymbol(p)}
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
    <td class="available"><span class="${version ? 'offer' : ''}" title="${esc(version || p.version)}">${version ? esc(version) : `<span class="current">${esc(p.version)}</span><span class="dash">—</span>`}</span></td>
    <td class="action">${packageAction(p)}</td>
  </tr>`;
}
const securityBadge = '<span class="security-label" title="Security review">SECURITY REVIEW</span>';
let duplicateNames = new Set();

function countLabel(count, total) {
  return count === total ? `${count} total` : `${count} of ${total}`;
}
function packageTable(items) {
  const headings = [
    ['name', 'Package'], ['version', 'Installed'],
    ['availableVersion', '<span class="available-heading">Available</span><span class="current">Version</span>']
  ];
  const columns = headings.map(([id, label]) => {
    const active = state.sort === id;
    const ascending = state.direction === 'asc';
    const order = active ? (ascending ? 'ascending' : 'descending') : 'none';
    return `<th scope="col" aria-sort="${order}"><button data-sort="${id}">${label}${active ? (ascending ? ' ↑' : ' ↓') : ''}</button></th>`;
  });
  return `<table class="package-table" aria-label="Installed packages">
    <thead><tr>${columns.join('')}<th scope="col">Action</th></tr></thead>
    <tbody>${items.map(row).join('')}</tbody>
  </table>`;
}

function refreshSecurityFilter() {
  const button = $('security-filter');
  const count = securityReviewCount;
  button.hidden = count === 0 && state.filter !== 'security';
  button.textContent = count ? `Security review · ${count}` : 'Security review';
}
function refreshInventoryControls() {
  refreshSecurityFilter();
  syncPackageActions();
}
let visiblePackages = [];
let pendingSearch = false;
const searchQueue = new MessageChannel();
function applySearch(changedNoteID) {
  pendingSearch = false;
  renderPackageList({ searchOnly: true, changedNoteID });
}
searchQueue.port1.onmessage = () => { if (pendingSearch) applySearch(); };

function render() {
  pendingSearch = false;
  syncScopePicker();
  $('package-type').hidden = state.filter === 'security';
  $('package-type').value = state.type;
  $('sort').value = state.sort;
  $('direction').textContent = state.direction === 'asc' ? '↑' : '↓';
  $('manage-notes').hidden = state.filter !== 'notes';
  refreshNoteCount();
  renderPackageList();
  refreshInventoryControls();
}
function sameVisiblePackages(items) {
  return items.length === visiblePackages.length && items.every((p, i) => p === visiblePackages[i]);
}
function renderPackageList({ searchOnly = false, changedNoteID } = {}) {
  if (
    !sortedPackages ||
    sortedPackages.sort !== state.sort ||
    sortedPackages.direction !== state.direction
  ) {
    sortedPackages = {
      sort: state.sort,
      direction: state.direction,
      items: [...allPackages].sort(compare)
    };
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
  visiblePackages = filtered;
  const allMatchCount = scope === 'direct' && query && !filtered.length
    ? allPackages.filter((p) => matches(p, query, 'all')).length
    : 0;
  const checking = state.filter === 'security' && brewData.securityCheck?.status === 'checking';
  $('package-list').innerHTML = checking
    ? '<p class="empty" role="status">Checking formulae…</p>'
    : allMatchCount
    ? `<p class="empty scope-empty">No matching direct installs.
         <button type="button" class="subtle-btn" id="show-all-matches">Show ${allMatchCount} ${allMatchCount === 1 ? 'match' : 'matches'} in all installs</button></p>`
    : filtered.length ? packageTable(filtered)
    : `<p class="empty">${emptyListMessage()}</p>`;
  syncListSelection();
  $('results').textContent =
    checking ? '' : filtered.length === 0 ? 'No results' : countLabel(filtered.length, allPackages.length);
  document
    .querySelectorAll('[data-filter]')
    .forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.filter === state.filter)));
}
function sortBy(col, trigger) {
  const focus = captureInventoryFocus(trigger);
  state.direction = state.sort === col && state.direction === 'asc' ? 'desc' : 'asc';
  state.sort = col;
  render();
  restoreInventoryFocus(focus);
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
  if (!updateBusy()) window.webkit.messageHandlers.refreshInventory.postMessage(null);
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
$('category').addEventListener('change', (event) => {
  resetListPosition();
  state.category = event.target.value;
  render();
});
$('package-type').onchange = () => {
  state.type = $('package-type').value;
  resetListPosition();
  render();
};
$('sort').onchange = () => sortBy($('sort').value, $('sort'));
$('direction').onclick = () => sortBy(state.sort, $('direction'));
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
    $('scope-toggle').focus({ preventScroll: true });
    return;
  }
  const sorting = event.target.closest('[data-sort]');
  if (sorting) {
    sortBy(sorting.dataset.sort, sorting);
    return;
  }
  const tr = event.target.closest('.package-row');
  if (!tr) return;
  openPackage(tr.dataset.key);
});
window.setInventory = function (data, { preserveView = true, relaunchView, cached = false } = {}) {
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
  usedByFormulaIDs = indexUsedByFormulae(data.formulae);
  updateSecurityFindings(data.securityCheck);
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
  updates.innerHTML = `Updates <b>${updateCount}</b>`;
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

// Patch security content in place unless the selected filter's membership changes.
function patchSecurityRows() {
  for (const row of document.querySelectorAll('.package-row')) {
    const p = packagesByID.get(row.dataset.key);
    if (!p || p.type !== 'formula') continue;
    const title = row.querySelector('.package-title');
    const label = title.querySelector('.security-label');
    if (!needsSecurityReview(p)) label?.remove();
    else if (!label) title.insertAdjacentHTML('beforeend', securityBadge);
  }
}
window.setSecurityCheck = function (report, snapshotID, deliverySequence) {
  if (brewData?.snapshotID !== snapshotID) return;
  if (!Number.isSafeInteger(deliverySequence) || deliverySequence <= lastSecurityDeliverySequence) return;
  // Do not reset for setInventory: revisiting a snapshot must not revive queued calls.
  lastSecurityDeliverySequence = deliverySequence;
  const view = captureInventoryView();
  const previousFilter = state.filter;
  const wasChecking = brewData.securityCheck?.status === 'checking';
  brewData.securityCheck = report;
  updateSecurityFindings(report);
  let needsRender = state.filter !== previousFilter;
  if (state.filter === 'security') {
    const query = state.query.trim().toLowerCase();
    needsRender ||= wasChecking || report?.status === 'checking' ||
      !sameVisiblePackages(sortedPackages.items.filter(p => matches(p, query, 'all')));
  }
  if (needsRender) render();
  else {
    patchSecurityRows();
    refreshSecurityFilter();
  }
  patchSecurityDetail();
  restoreInventoryView(view);
};
