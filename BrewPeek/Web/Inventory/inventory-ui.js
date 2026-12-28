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
  const updated = brewData?.environment?.updated || '';
  // Cached snapshots use yyyy.MM.dd HH:mm z. Never present an older day as today's time.
  const stamp = /^(\d{4})\.(\d{2})\.(\d{2}) (\d{2}):(\d{2}) (.+)$/.exec(updated);
  let value = updated;
  if (stamp) {
    const [, year, month, day, hour, minute] = stamp;
    const now = new Date();
    const today = +year === now.getFullYear() && +month === now.getMonth()+1 && +day === now.getDate();
    const date = today ? 'Today' : `${year}.${month}.${day}`;
    const time = `${+hour % 12 || 12}:${minute} ${+hour < 12 ? 'AM' : 'PM'}`;
    value = today && compactLayout.matches ? time : `${date}, ${time}`;
  }
  $('footer-updated').textContent = updated && !mediumHeader.matches ? 'Last updated · ' + value : value;
}
for (const size of [compactLayout, mediumHeader]) size.addEventListener('change', renderUpdatedTime);

function refreshInventoryStatus() {
  const updated = brewData?.environment?.updated;
  const suffix =
    inventoryRefreshState === 'refreshing'
      ? ' · Refreshing…'
      : inventoryRefreshState === 'failed'
        ? ' · Refresh failed — showing saved data'
        : '';
  renderUpdatedTime();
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
const formulaScopes = [...scopePicker.options].filter(o => ['leaf', 'dependency'].includes(o.value));

function syncScopePicker() {
  scopePicker.hidden = isReviewTab(state.filter);
  for (const option of formulaScopes) {
    if (state.type === 'cask') option.remove();
    else if (!option.parentNode) scopePicker.append(option);
  }
  scopePicker.value = effectiveScope();
}

syncCompactLayout();
