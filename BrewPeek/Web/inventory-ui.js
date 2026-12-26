// Preserve the reading position while replacing a snapshot, including removed rows.
let inventoryRefreshState = 'refreshing';

let installingAppUpdate = false;
let nativeAppInstallEnabled = false;
const appInstallButton = $('app-update-install');
appInstallButton.addEventListener('click', () => {
  if (!appInstallButton.disabled) postUpdate({action: 'installAppUpdate', offerID: appInstallButton.dataset.offerId});
});
function setReleaseLink(link, version, current) {
  link.textContent = version ? version + (current ? '' : ' available') : '';
  if (version && /^[0-9]+[.][0-9]+[.][0-9]+$/.test(version)) {
    link.href = 'https://github.com/kameronkim/brewpeek/releases/tag/v' + version;
    link.setAttribute('aria-label', 'View ' + (current ? 'current' : 'available') + ' BrewPeek ' + version + ' release notes');
  } else {
    link.removeAttribute('href');
    link.removeAttribute('aria-label');
  }
}
window.setAppUpdateVersion = function (version, offerID, enabled, installing = false, currentVersion) {
  const current = $('app-current-version');
  current.hidden = !currentVersion;
  setReleaseLink(current, currentVersion, true);
  const label = $('app-update-version');
  setReleaseLink($('app-release-notes'), version, false);
  label.hidden = !version;
  appInstallButton.hidden = !version || !offerID;
  appInstallButton.dataset.offerId = offerID || '';
  nativeAppInstallEnabled = Boolean(enabled);
  appInstallButton.disabled = !nativeAppInstallEnabled || updateBusy() || queuedUpdates.size > 0;
  appInstallButton.textContent = installing ? 'Updating…' : 'Update';
  if (installingAppUpdate !== installing) {
    installingAppUpdate = installing;
    if (installing) backUpRelaunchDrafts();
    syncActionAvailability();
  }
};
function captureInventoryFocus(element = document.activeElement) {
  if (!element || element === document.body) return null;
  const row = element.closest('.package-row, #package-detail');
  return {
    element,
    id: element.id,
    key: row?.dataset.key,
    inDetail: row === inspector,
    update: element.hasAttribute('data-update'),
    uninstall: element.hasAttribute('data-uninstall'),
    versions: element.hasAttribute('data-version-cleanup'),
    reveal: element.dataset.reveal,
    path: element.dataset.reveal ? element.textContent : null,
    noteAction: element.dataset.noteAction,
    selection: element.matches('.note-editor') ? [element.selectionStart, element.selectionEnd] : null,
    sort: element.dataset.sort
  };
}
function restoreInventoryFocus(focus) {
  if (!focus) return;
  let element = focus.element.isConnected ? focus.element : focus.id ? $(focus.id) : null;
  if (focus.key && (!element || element.disabled)) {
    const row = [...document.querySelectorAll('.package-row')].find(
      (r) => r.dataset.key === focus.key
    );
    const detail = inspector.open && inspector.dataset.key === focus.key ? inspector : null;
    const noteControl = focus.noteAction && detail?.querySelector(
      '[data-note-action="' + CSS.escape(focus.noteAction) + '"]'
    );
    if (focus.inDetail && !detail) return;
    if (focus.reveal) {
      element = detail && [...detail.querySelectorAll('[data-reveal]')].find(
        button => button.dataset.reveal === focus.reveal && button.textContent === focus.path
      );
    } else if (focus.versions) {
      element = detail?.querySelector('[data-version-cleanup]:not(:disabled)');
    } else if (focus.uninstall) {
      element = detail?.querySelector('[data-uninstall]:not(:disabled)');
    } else {
      element = noteControl || (focus.inDetail ? detail : row)?.querySelector(
        focus.update ? '[data-update]:not(:disabled)' : '.package-button'
      );
    }
  }
  if (!element && focus.sort) {
    element = $('package-list').querySelector(`[data-sort="${CSS.escape(focus.sort)}"]`);
  }
  if (!element || element.disabled || !element.getClientRects().length) return;
  element.focus({ preventScroll: true });
  if (focus.selection && element.matches('.note-editor')) element.setSelectionRange(...focus.selection);
}
function captureInventoryView(maxAnchors = Infinity) {
  const view = { filter: state.filter, x: scrollX, y: scrollY, anchors: [], focus: captureInventoryFocus() };
  if (view.y <= 0) return view;
  const toolbarBottom = document.querySelector('.toolbar').getBoundingClientRect().bottom;
  const summary = $('operation-summary');
  const top = document.querySelector('.package-table thead')?.getBoundingClientRect().bottom || toolbarBottom;
  const bottom = summary.hidden ? innerHeight : summary.getBoundingClientRect().top;
  const rows = [...document.querySelectorAll('.package-row')];
  const visible = (row) => {
    const rect = row.getBoundingClientRect();
    return rect.bottom > top && rect.top < bottom;
  };
  const focused = document.activeElement?.closest('.package-row');
  const index = focused && visible(focused) ? rows.indexOf(focused) : rows.findIndex(visible);
  if (index < 0) return view;
  // Prefer following rows, then work backwards if the anchor is near the end.
  const anchors = rows.slice(index, index + maxAnchors);
  for (let i = index - 1; i >= 0 && anchors.length < maxAnchors; i--) anchors.push(rows[i]);
  view.anchors = anchors.map(row => ({ key: row.dataset.key, top: row.getBoundingClientRect().top }));
  return view;
}
window.captureRelaunchView = async function () {
  while (pendingNoteWrites.size) await Promise.allSettled(pendingNoteWrites);
  const drafts = currentNoteDrafts();
  const { x, y, anchors } = captureInventoryView(3);
  const { query, filter, type, scope, category, sort, direction } = state;
  return { query, filter, type, scope, category, sort, direction, drafts, selectedPackageID: selectedPackageID || '',
    expanded: inspector.open ? [inspector.dataset.key] : [], securityReturnTab, x, y, anchors };
};

function applyRelaunchView(saved) {
  const tabs = ['all', 'updates', 'notes'];
  if (tabs.includes(saved.securityReturnTab)) securityReturnTab = saved.securityReturnTab;
  if ([...tabs, 'security'].includes(saved.filter)) state.filter = saved.filter;
  // 0.6.x stored Formula and Cask as separate Library tabs.
  const type = saved.type ?? saved.filter;
  if (['formula', 'cask'].includes(type)) state.type = type;
  if (typeof saved.selectedPackageID === 'string') selectedPackageID = saved.selectedPackageID;
  if (['all', 'direct', 'leaf', 'dependency'].includes(saved.scope)) state.scope = saved.scope;
  if (['name', 'version', 'status', 'availableVersion'].includes(saved.sort)) state.sort = saved.sort;
  if (['asc', 'desc'].includes(saved.direction)) state.direction = saved.direction;
  if (typeof saved.category === 'string') state.category = saved.category;
  if (typeof saved.query === 'string') $('search').value = state.query = saved.query;
  const view = { x: Number(saved.x) || 0, y: Number(saved.y) || 0,
    anchors: Array.isArray(saved.anchors) ? saved.anchors.filter(a => Number.isFinite(a?.top)) : [] };
  if (view.anchors.length) pendingRelaunchPosition = {view, filter: state.filter};
  return view;
}

// A filtered list can initially be empty while its notes or security report load.
let pendingRelaunchPosition = null;
function cancelRelaunchPosition() {
  pendingRelaunchPosition = null;
}
const scrollKeys = new Set(['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' ']);
document.addEventListener('keydown', event => {
  if (pendingRelaunchPosition && scrollKeys.has(event.key) && !event.isComposing &&
      !event.target.closest?.('input, textarea, select, [contenteditable]')) cancelRelaunchPosition();
}, true);
for (const event of ['wheel', 'pointerdown', 'input']) {
  document.addEventListener(event, cancelRelaunchPosition, {capture: true, passive: true});
}
window.addEventListener('scroll', () => {
  if (pendingRelaunchPosition && scrollY !== pendingRelaunchPosition.y) cancelRelaunchPosition();
});

function restoreInventoryView(view) {
  if (pendingRelaunchPosition) {
    const pending = pendingRelaunchPosition;
    const waiting = ((state.query.trim() || state.filter === 'notes') && !notesReady && !notesLoadFailed) ||
      (state.filter === 'security' && brewData.securityCheck?.status === 'checking');
    if (pending.filter !== state.filter) cancelRelaunchPosition();
    else if (!waiting) {
      view = pending.view;
      cancelRelaunchPosition();
    }
  }
  // The last update or finding may have disappeared during a refresh.
  if (view.filter && view.filter !== state.filter) {
    const saved = readingPositions.get(state.filter);
    selectedPackageID = saved?.selectedPackageID ?? null;
    syncListSelection();
    view = { ...view, y: saved?.y ?? 0, anchors: saved?.anchors ?? [] };
  }
  let y = view.y;
  if (view.anchors.length) {
    const rows = new Map([...document.querySelectorAll('.package-row')].map(r => [r.dataset.key, r]));
    const anchor = view.anchors.find(a => rows.has(a.key));
    if (anchor) y = scrollY + rows.get(anchor.key).getBoundingClientRect().top - anchor.top;
  }
  scrollTo(view.x, y);
  if (pendingRelaunchPosition) pendingRelaunchPosition.y = scrollY;
  restoreInventoryFocus(view.focus);
}
function refreshInventoryStatus() {
  const updated = brewData.environment?.updated;
  const suffix =
    inventoryRefreshState === 'refreshing'
      ? ' · Refreshing…'
      : inventoryRefreshState === 'failed'
        ? ' · Refresh failed — showing saved data'
        : '';
  $('footer-updated').textContent = updated ? 'Last updated · ' + updated : '';
  $('footer-updated').title = (updated || '') + suffix;
  const warning = inventoryRefreshState === 'failed' ? 'Refresh failed — showing saved data'
    : brewData?.updateCheck?.status === 'failed' ? 'Update check unavailable' : '';
  $('inventory-warning').hidden = !warning;
  $('inventory-warning').textContent = warning;
  $('refresh').classList.toggle('refreshing', inventoryRefreshState === 'refreshing');
  $('refresh').setAttribute('aria-busy', String(inventoryRefreshState === 'refreshing'));
  $('refresh').title =
    inventoryRefreshState === 'refreshing' ? 'Refreshing inventory…' : 'Refresh (⌘R)';
}
window.setRefreshState = function (value) {
  inventoryRefreshState = value;
  refreshInventoryStatus();
  syncActionAvailability();
};
window.focusPackageSearch = function () {
  if ($('notes-library').open && !$('notice').open) {
    $('notes-search').focus();
    $('notes-search').select();
    return;
  }
  if (document.querySelector('dialog[open]')) return;
  $('search').focus({ preventScroll: true });
  $('search').select();
};
document.addEventListener('keydown', (event) => {
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f') {
    event.preventDefault();
    window.focusPackageSearch();
  }
});

const scopePicker = $('scope-picker');
const scopeToggle = $('scope-toggle');
const scopeMenu = $('scope-menu');
const scopeOptions = [...scopeMenu.querySelectorAll('[data-scope]')];

function syncScopePicker() {
  const scope = effectiveScope();
  scopePicker.hidden = isReviewTab(state.filter);
  for (const option of scopeOptions) {
    const value = option.dataset.scope;
    option.hidden = state.type === 'cask' && (value === 'leaf' || value === 'dependency');
    option.setAttribute('aria-checked', String(value === scope));
    if (value === scope) scopeToggle.textContent = option.textContent;
  }
  if (scopePicker.hidden) closeScopeMenu();
}

function openScopeMenu() {
  scopeMenu.hidden = false;
  scopeToggle.setAttribute('aria-expanded', 'true');
  scopeMenu.querySelector('[aria-checked="true"]').focus({ preventScroll: true });
}
function closeScopeMenu() {
  scopeMenu.hidden = true;
  scopeToggle.setAttribute('aria-expanded', 'false');
}
scopeToggle.addEventListener('click', () => {
  if (scopeMenu.hidden) openScopeMenu();
  else closeScopeMenu();
});
scopeToggle.addEventListener('keydown', (event) => {
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    openScopeMenu();
  }
});
scopeMenu.addEventListener('click', (event) => {
  const option = event.target.closest('[data-scope]');
  if (!option || option.hidden) return;
  resetListPosition();
  state.scope = option.dataset.scope;
  closeScopeMenu();
  render();
  scopeToggle.focus({ preventScroll: true });
});
scopeMenu.addEventListener('keydown', (event) => {
  const options = scopeOptions.filter(option => !option.hidden);
  const index = options.indexOf(document.activeElement);
  let next;
  switch (event.key) {
    case 'Tab':
      scopeToggle.focus({ preventScroll: true });
      closeScopeMenu();
      return;
    case 'Escape':
      event.preventDefault();
      closeScopeMenu();
      scopeToggle.focus({ preventScroll: true });
      return;
    case 'ArrowDown': next = (index + 1) % options.length; break;
    case 'ArrowUp': next = (index + options.length - 1) % options.length; break;
    case 'Home': next = 0; break;
    case 'End': next = options.length - 1; break;
    default: return;
  }
  event.preventDefault();
  options[next].focus({ preventScroll: true });
});
scopePicker.addEventListener('focusout', (event) => {
  if (!scopeMenu.hidden && !scopePicker.contains(event.relatedTarget)) closeScopeMenu();
});
document.addEventListener('pointerdown', (event) => {
  if (!scopeMenu.hidden && !scopePicker.contains(event.target)) closeScopeMenu();
});
