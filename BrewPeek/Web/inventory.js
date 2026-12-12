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
  expanded: new Set()
};
let lastBrowseTab = 'all';
let securityReturnTab = 'all';
let allPackages = [];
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
  return tab === 'updates' || tab === 'security';
}
function effectiveScope() {
  // Keep the browsing choice while a tab temporarily cannot apply it.
  if (isReviewTab(state.filter) ||
      (state.filter === 'cask' && (state.scope === 'leaf' || state.scope === 'dependency'))) return 'all';
  return state.scope;
}
function matches(p, query, scope) {
  return (
    (!query || packageSearch.get(p).includes(query) || packageNotes.get(key(p))?.toLowerCase().includes(query) ||
      formerNotes(p).some(([id, text]) => id.toLowerCase().includes(query) || text.toLowerCase().includes(query))) &&
    (state.category === 'all' || p.category === state.category) &&
    (state.filter === 'all' || state.filter === p.type ||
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
function field(label, content, wide = false) {
  return `<div class="detail-field${wide === 'full' ? ' full' : wide ? ' wide' : ''}"><dt>${label}</dt><dd>${content}</dd></div>`;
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
  return field('SECURITY · HOMEBREW', content, true);
}
const deprecationReasons = new Map([
  ['deprecated_upstream', 'Deprecated by the upstream project.'],
  ['unsupported', 'No longer supported upstream.'],
  ['unmaintained', 'No longer maintained upstream.'],
  ['does_not_build', 'The package no longer builds.'],
  ['no_license', 'No license is available.'],
  ['repo_archived', 'The upstream repository has been archived.'],
  ['repo_removed', 'The upstream repository has been removed.'],
  ['unreachable', 'The upstream project is no longer reliably reachable.'],
  ['versioned_formula', 'This is a versioned Formula.'],
  ['checksum_mismatch', 'The upstream source checksum has changed.'],
  ['discontinued', 'Discontinued by the upstream project.'],
  ['moved_to_mas', 'Now distributed exclusively through the Mac App Store.'],
  ['no_longer_available', 'No longer available upstream.'],
  ['no_longer_meets_criteria', 'No longer meets Homebrew’s Cask criteria.'],
  ['fails_gatekeeper_check', 'Does not pass the macOS Gatekeeper check.']
]);
function deprecationDetail(p) {
  if (p.deprecated !== true) return '';
  const replacements = [];
  if (p.replacementFormula) replacements.push(esc(p.replacementFormula) + ' · Formula');
  if (p.replacementCask) replacements.push(esc(p.replacementCask) + ' · Cask');
  const reason = deprecationReasons.get(p.deprecationReason) || p.deprecationReason;
  return (reason ? field('DEPRECATION', esc(reason), replacements.length ? true : 'full') : '') +
    (replacements.length ? field('REPLACEMENT', replacements.join('<br>')) : '');
}
function detail(p) {
  let fields =
    deprecationDetail(p) + field('CATEGORY', esc(p.category)) +
    field(
      'INSTALL ORIGIN',
      p.direct ? 'Explicitly requested' : 'No direct installation recorded'
    ) +
    field('HOMEPAGE', safeLink(p.homepage), true) +
    field('SOURCE TAP', esc(p.tap)) +
    field('DEPENDENCIES', list(p.dependencies)) +
    field('USED BY · INSTALLED FORMULAE', usedByWithNotes(p.usedBy)) +
    field('DISK USAGE', size(p.size)) +
    field('INSTALLED PATH', list(p.paths), true) + securityDetail(p);
  if (p.type === 'cask') {
    fields += field(
      'ACTUAL APP',
      p.apps.length
        ? p.apps
            .map(
              (a) =>
                `${esc(a.version)}<br>${esc(a.path)}<br>${size(a.kib == null ? null : a.kib * 1024)}`
            )
            .join('<br>')
        : p.appExpected
          ? 'App bundle not found at the registered location'
          : 'No app bundle expected',
      'full'
    );
  }
  fields += packageNoteFields(p);
  const disabled = packageActionsUnavailable() ? ' disabled' : '';
  const actions = p.type === 'cask' || p.direct === true
    ? `<button class="subtle-btn uninstall-btn" data-uninstall="${esc(key(p))}"${disabled}>Uninstall</button>`
    : '';
  const versions = p.type === 'formula' && p.installedVersions?.length > 1
    ? `<button class="subtle-btn" data-version-cleanup="${esc(key(p))}"${disabled}>Manage versions</button>` : '';
  return `<div class="details-grid"><dl style="display:contents">${fields}</dl>${versions || actions ? `<div class="detail-actions">${versions}${actions}</div>` : ''}</div>`;
}
function packageDescription(p) {
  return p.type === 'cask' ? [p.displayName, p.description].filter(Boolean).join(' · ') : p.description;
}
function row(p) {
  const id = 'detail-' + encodeURIComponent(key(p)),
    open = state.expanded.has(key(p));
  const note = listNote(p);
  return `<tr class="package-row" data-key="${esc(key(p))}"><td><button class="package-button" aria-expanded="${open}" aria-controls="${esc(id)}"><span class="chevron" aria-hidden="true">${open ? '−' : '+'}</span><span class="package-name">${highlighted(p.name)}</span>${p.deprecated === true ? '<span class="deprecated-label">DEPRECATED</span>' : ''}${needsSecurityReview(p) ? '<span class="security-label">SECURITY REVIEW</span>' : ''}<span class="sr-only"> details</span></button><p class="description${note ? ' personal-note' : ''}">${highlighted(note || packageDescription(p))}</p></td><td class="version"><div class="version-content"><span class="installed-value" title="${esc(p.version)}">${esc(p.version)}</span>${p.availableVersion ? `<span class="available-version"><span class="available-value" title="${esc(p.availableVersion)}">Available: ${esc(p.availableVersion)}</span></span><button class="update-btn row-update" data-update="${esc(key(p))}"${packageActionsUnavailable() ? ' disabled' : ''}>Update</button>` : ''}</div></td>${p.type === 'formula' ? `<td><span class="status ${p.leaf ? 'leaf' : ''}">${status(p)}</span>${p.direct ? '<span class="direct-label">DIRECT</span>' : ''}</td>` : ''}</tr><tr class="detail-row" id="${esc(id)}" ${open ? '' : 'hidden'}><td colspan="${p.type === 'formula' ? 3 : 2}">${open ? detail(p) : ''}</td></tr>`;
}
function countLabel(count, total) {
  return count === total ? `${count} total` : `${count} of ${total}`;
}
function section(type, items) {
  const title = type === 'formula' ? 'Formulae' : 'Casks',
    total = type === 'formula' ? brewData.formulae.length : brewData.casks.length;
  return `<section class="section" id="${type}"><table class="package-table ${type}" aria-label="${title}"><colgroup>${(type === 'formula' ? [54, 26, 20] : [54, 46]).map((width) => `<col style="width:${width}%">`).join('')}</colgroup><thead><tr class="section-heading-row"><th colspan="${type === 'formula' ? 3 : 2}"><div class="section-title"><h2>${title}</h2><span class="count">${countLabel(items.length, total)}</span></div></th></tr><tr class="sort-heading-row">${(type === 'formula' ? ['name', 'version', 'status'] : ['name', 'version']).map((col) => `<th scope="col" aria-sort="${state.sort === col ? (state.direction === 'asc' ? 'ascending' : 'descending') : 'none'}"><button data-sort="${col}">${col.toUpperCase()} ${state.sort === col ? (state.direction === 'asc' ? '↑' : '↓') : '↕'}</button></th>`).join('')}</tr></thead><tbody>${items.map(row).join('')}</tbody></table>${items.length ? '' : '<p class="empty">No matching packages.</p>'}</section>`;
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
  const visibleTypes =
    state.filter === 'cask'
      ? ['cask']
      : (state.filter === 'formula' || state.filter === 'security' || scope === 'leaf' || scope === 'dependency')
        ? ['formula']
        : ['formula', 'cask'];
  const checking = state.filter === 'security' && brewData.securityCheck?.status === 'checking';
  $('packages').innerHTML = checking
    ? '<p class="empty" role="status">Checking formulae…</p>'
    : allMatchCount
    ? `<p class="empty scope-empty">No matching direct installs.
         <button type="button" class="subtle-btn" id="show-all-matches">Show ${allMatchCount} ${allMatchCount === 1 ? 'match' : 'matches'} in all installs</button></p>`
    : visibleTypes.map((t) => section(t, filtered.filter((p) => p.type === t))).join('');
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
function renderOverview() {
  const env = brewData.environment;
  $('footer-updated').textContent = 'Last updated · ' + env.updated;
  const leafCount = brewData.formulae.filter((p) => p.leaf).length;
  const directCount = brewData.formulae.filter((p) => p.direct).length;
  $('overview').innerHTML =
    `<div class="metric metric-main"><span class="metric-label">INSTALLED</span><strong>${allPackages.length}</strong><small>PACKAGES<br>ON THIS MAC</small></div><div class="metric formula-metric"><span class="metric-label">FORMULAE</span><strong>${brewData.formulae.length}</strong></div><div class="metric metric-leaf"><span class="metric-label">LEAVES</span><strong>${leafCount}</strong></div><div class="metric metric-inline"><span class="metric-label">CASKS</span><strong>${brewData.casks.length}</strong></div><div class="metric metric-inline"><span class="metric-label">TAPS</span><strong>${brewData.taps.length}</strong></div>`;
  $('overview-note').textContent =
    `${directCount} directly installed formulae · Formula disk usage ${size(env.cellarSize)}`;
  if (brewData.updateCheck?.status === 'failed')
    $('overview-note').textContent += ' · Update check unavailable';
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
    ['Homebrew Prefix', env.prefix],
    ['Homebrew Version', env.brewVersion],
    ['Architecture', env.architecture],
    ['macOS', env.macOS + ' (' + env.build + ')'],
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
  state.category = event.target.value;
  render();
});
document.querySelectorAll('[data-filter]').forEach((b) => {
  b.addEventListener('click', () => {
    closeScopeMenu();
    if (b.dataset.filter === 'security' && state.filter !== 'security') securityReturnTab = state.filter;
    state.filter = b.dataset.filter === 'security' && state.filter === 'security' ? securityReturnTab : b.dataset.filter;
    if (!isReviewTab(state.filter)) lastBrowseTab = state.filter;
    render();
  });
});
$('packages').addEventListener('click', (event) => {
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
  const k = tr.dataset.key,
    p = allPackages.find((p) => key(p) === k);
  if (!p) return;
  const open = !state.expanded.has(k);
  if (open) state.expanded.add(k);
  else state.expanded.delete(k);
  tr.querySelector('button').setAttribute('aria-expanded', String(open));
  tr.querySelector('.chevron').textContent = open ? '−' : '+';
  const target = tr.nextElementSibling;
  target.hidden = !open;
  if (open) {
    target.firstElementChild.innerHTML = detail(p);
  }
});
window.captureRelaunchView = async function () {
  while (pendingNoteWrites.size) await Promise.allSettled(pendingNoteWrites);
  const drafts = Array.from(noteDrafts, ([id, draft]) => [id, draft.text]);
  const { x, y, anchors } = captureInventoryView(3);
  const { query, filter, scope, category, sort, direction } = state;
  return { query, filter, scope, category, sort, direction, drafts, expanded: [...state.expanded], lastBrowseTab, securityReturnTab,
    x, y, anchors };
};

function applyRelaunchView(saved) {
  const tabs = ['all', 'formula', 'cask'];
  if (tabs.includes(saved.lastBrowseTab)) lastBrowseTab = saved.lastBrowseTab;
  if ([...tabs, 'updates'].includes(saved.securityReturnTab)) securityReturnTab = saved.securityReturnTab;
  if ([...tabs, 'updates', 'security'].includes(saved.filter)) state.filter = saved.filter;
  if (['all', 'direct', 'leaf', 'dependency'].includes(saved.scope)) state.scope = saved.scope;
  if (['name', 'version', 'status'].includes(saved.sort)) state.sort = saved.sort;
  if (['asc', 'desc'].includes(saved.direction)) state.direction = saved.direction;
  if (typeof saved.category === 'string') state.category = saved.category;
  if (typeof saved.query === 'string') $('search').value = state.query = saved.query;
  if (Array.isArray(saved.expanded)) state.expanded = new Set(saved.expanded);
  if (Array.isArray(saved.drafts) && saved.drafts.length) {
    const installed = new Set(allPackages.map(key));
    for (const entry of saved.drafts) {
      if (!Array.isArray(entry)) continue;
      const [id, text] = entry;
      if (!installed.has(id) || typeof text !== 'string' || text.length > 300) continue;
      noteDrafts.set(id, {text: singleLineNote(text), saving: false});
      state.expanded.add(id);
    }
  }
  return { x: Number(saved.x) || 0, y: Number(saved.y) || 0,
    anchors: Array.isArray(saved.anchors) ? saved.anchors.filter(a => Number.isFinite(a?.top)) : [] };
}

window.setInventory = function (data, { preserveView = true, relaunchView } = {}) {
  allPackages = [...data.formulae, ...data.casks];
  const view = relaunchView && !brewData ? applyRelaunchView(relaunchView) :
    preserveView ? captureInventoryView() : null;
  brewData = data;
  syncUpdateRetryButtons();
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
  updates.hidden = updateCount === 0;
  updates.textContent = `Updates ${updateCount}`;
  if (!updateCount && securityReturnTab === 'updates') securityReturnTab = lastBrowseTab;
  if (!updateCount && state.filter === 'updates') state.filter = lastBrowseTab;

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
  refreshInventoryStatus();
  if (view) restoreInventoryView(view);
  renderNotesLibrary();
};

// Patch security content in place unless the selected filter's membership changes.
function patchSecurityRows() {
  const packages = new Map(allPackages.map(p => [key(p), p]));
  for (const row of document.querySelectorAll('.package-row')) {
    const p = packages.get(row.dataset.key);
    if (!p || p.type !== 'formula') continue;
    const button = row.querySelector('.package-button');
    const label = button.querySelector('.security-label');
    if (needsSecurityReview(p) && !label) {
      const badge = document.createElement('span');
      badge.className = 'security-label';
      badge.textContent = 'SECURITY REVIEW';
      button.insertBefore(badge, button.querySelector('.sr-only'));
    } else if (!needsSecurityReview(p)) label?.remove();
    const detailRow = row.nextElementSibling;
    if (detailRow.hidden) continue;
    const fields = detailRow.querySelector('dl');
    const previous = [...fields.querySelectorAll('.detail-field')].find(
      field => field.querySelector('dt').textContent === 'SECURITY · HOMEBREW'
    );
    const content = securityDetail(p);
    if (previous) {
      if (content) previous.outerHTML = content;
      else previous.remove();
    } else if (content) fields.insertAdjacentHTML('beforeend', content);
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
  if (needsRender)
    render();
  else {
    patchSecurityRows();
    refreshInventoryControls();
  }
  restoreInventoryView(view);
};
