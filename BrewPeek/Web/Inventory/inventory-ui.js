// Preserve the reading position while replacing a snapshot, including removed rows.
let inventoryRefreshState = 'refreshing';

let installingAppUpdate = false;
let nativeAppInstallEnabled = false;
const appInstallButton = $('app-update-install');
appInstallButton.addEventListener('click', () => {
  if (!appInstallButton.hidden && !appInstallButton.disabled) postUpdate({action: 'installAppUpdate', offerID: appInstallButton.dataset.offerId});
});

function syncAppInstallAvailability() {
  appInstallButton.disabled = !canInstallAppUpdate();
}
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
  const downloadable = Boolean(version && offerID);
  label.hidden = !version || downloadable;
  const release = $('available-release');
  setReleaseLink(release, downloadable ? version : null, false);
  release.hidden = !release.hasAttribute('href');
  if (!release.hidden) release.textContent = `Release notes · ${version}`;
  appInstallButton.hidden = !downloadable;
  appInstallButton.dataset.offerId = offerID || '';
  nativeAppInstallEnabled = downloadable && enabled && !installing;
  syncAppInstallAvailability();
  appInstallButton.textContent = installing ? 'Updating…' : `Update ${version || ''}`.trim();
  if (downloadable && !installing) {
    const shortcut = document.createElement('kbd');
    shortcut.textContent = '⇧⌘U';
    appInstallButton.append(shortcut);
  }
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
    queue: element.matches('[data-enqueue], [data-dequeue]'),
    details: element.matches('.inspect'),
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
    } else if (focus.queue) {
      element = (focus.inDetail ? detail : row)?.querySelector('[data-enqueue], [data-dequeue]');
    } else if (focus.details) {
      element = row?.querySelector('.inspect');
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

const mediumHeader = matchMedia('(max-width: 800px)');
function renderUpdatedTime() {
  const date = new Date(brewData?.updateCheck?.lastSuccessAt || '');
  const label = $('footer-updated');
  if (!Number.isFinite(date.getTime())) {
    label.textContent = '';
    return;
  }
  const two = n => String(n).padStart(2, '0');
  const today = date.toDateString() === new Date().toDateString();
  const day = today ? 'Today' : [date.getFullYear(), two(date.getMonth()+1), two(date.getDate())].join('.');
  const hour = date.getHours();
  const time = `${hour % 12 || 12}:${two(date.getMinutes())} ${hour < 12 ? 'AM' : 'PM'}`;
  const value = today && compactLayout.matches ? time : `${day}, ${time}`;
  label.textContent = mediumHeader.matches ? value : 'Last checked · ' + value;
  return date.toLocaleString();
}
for (const size of [compactLayout, mediumHeader]) size.addEventListener('change', renderUpdatedTime);

window.setPackageCheckTime = function (id, time) {
  if (!brewData?.updateCheck || id !== brewData.snapshotID) return;
  const previous = Date.parse(brewData.updateCheck.lastSuccessAt);
  if (Date.parse(time) > (Number.isFinite(previous) ? previous : 0)) {
    brewData.updateCheck.lastSuccessAt = time;
    refreshInventoryStatus();
  }
};

function refreshInventoryStatus() {
  const updated = renderUpdatedTime();
  const suffix =
    inventoryRefreshState === 'refreshing'
      ? ' · Refreshing…'
      : inventoryRefreshState === 'failed'
        ? ' · Refresh failed — showing saved data'
        : '';
  $('footer-updated').title = updated ? updated + suffix : suffix.slice(3);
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

const filtersButton = $('filters-button');
const filtersPanel = $('package-filters');

function setFiltersExpanded(expanded) {
  filtersButton.setAttribute('aria-expanded', String(expanded));
  filtersPanel.hidden = !expanded;
}

function syncCompactLayout() {
  const compact = compactLayout.matches;
  const overview = document.querySelector('.overview');
  const security = $('security-filter');
  const restoreSecurity = document.activeElement === security;
  if (compact) {
    $('environment').querySelector('.dialog-heading').after($('overview'));
    filtersButton.before(security);
  } else {
    overview.prepend($('overview'), security);
  }
  if (brewData) refreshSecurityFilter();
  if (restoreSecurity) security.focus({ preventScroll: true });
  setFiltersExpanded(!compact || filtersPanel.contains(document.activeElement));
}

filtersButton.onclick = event => {
  setFiltersExpanded(filtersPanel.hidden);
  if (event.detail) focusPackageList();
};
compactLayout.addEventListener('change', syncCompactLayout);

const scopePicker = $('scope-picker');
const scopeMenu = $('scope-menu');
const scopeOptions = [...scopeMenu.children];

function closeScopeMenu() {
  scopeMenu.hidden = true;
  scopePicker.setAttribute('aria-expanded', 'false');
}

function syncScopePicker() {
  const browsing = state.filter === 'all';
  const scope = effectiveScope();
  $('scope-readout').hidden = !browsing;
  if (!browsing) closeScopeMenu();
  scopePicker.value = scope;
  const query = state.query.trim().toLowerCase();
  for (const option of scopeOptions) {
    option.hidden = !isScopeAvailable(option.value);
    option.setAttribute('aria-checked', String(scope === option.value));
    if (!scopeMenu.hidden && !option.hidden) {
      option.querySelector('small').textContent = allPackages.filter(p => matches(p, query, option.value)).length;
    }
  }
}

scopePicker.onclick = () => {
  if (!scopeMenu.hidden) return closeScopeMenu();
  if (state.filter !== 'all') switchPackageView('all');
  scopeMenu.hidden = false;
  scopePicker.setAttribute('aria-expanded', 'true');
  syncScopePicker();
  scopeMenu.querySelector('[aria-checked=true]').focus({ preventScroll: true });
};

function selectScope(value) {
  closeScopeMenu();
  if (state.scope !== value) {
    state.scope = value;
    resetListPosition();
    render();
  }
  focusPackageList();
}

scopeMenu.onclick = event => {
  const option = event.target.closest('button');
  if (option && !option.hidden) selectScope(option.value);
};

function cycleScope(reverse = false) {
  const options = scopeOptions.filter(option => !option.hidden);
  const index = options.findIndex(option => option.value === effectiveScope());
  const step = reverse ? -1 : 1;
  selectScope(options[(index + options.length + step) % options.length].value);
}

$('scope-readout').onclick = () => cycleScope();

function dismissOutsideScope(event) {
  if (!scopeMenu.hidden && !scopePicker.contains(event.target) && !scopeMenu.contains(event.target)) closeScopeMenu();
}
document.addEventListener('pointerdown', dismissOutsideScope, true);
document.addEventListener('focusin', dismissOutsideScope);
window.addEventListener('blur', closeScopeMenu);

function navigateScopeMenu(event) {
  const options = scopeOptions.filter(option => !option.hidden);
  const index = options.indexOf(document.activeElement);
  if (event.key === 'Tab') {
    closeScopeMenu();
    if (!event.repeat) cyclePackageViews(event.shiftKey);
    return;
  }
  if (event.key === 'Escape') {
    closeScopeMenu();
    focusPackageList();
  } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    const step = event.key === 'ArrowDown' ? 1 : -1;
    options[(index + options.length + step) % options.length].focus({ preventScroll: true });
  } else if ((event.key === 'Enter' || event.key === ' ') && !event.repeat) {
    options[index]?.click();
  }
}

syncCompactLayout();
