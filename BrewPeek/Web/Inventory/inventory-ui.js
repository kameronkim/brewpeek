let inventoryRefreshState = 'refreshing';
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
    resetListPosition({ currentViewOnly: true });
    render();
  }
  focusPackageList();
}

scopeMenu.onclick = event => {
  const option = event.target.closest('button');
  if (option && !option.hidden) selectScope(option.value);
};

function adjacentScope(current, reverse) {
  const options = scopeOptions.filter(option => !option.hidden);
  const index = options.indexOf(current);
  return options[(index + (reverse ? -1 : 1) + options.length) % options.length];
}

function cycleScope(reverse = false) {
  const current = scopeMenu.querySelector('[aria-checked=true]');
  selectScope(adjacentScope(current, reverse).value);
}

$('scope-readout').onclick = () => cycleScope();

function dismissOutsideScope(event) {
  if (!scopeMenu.hidden && !scopePicker.contains(event.target) && !scopeMenu.contains(event.target)) closeScopeMenu();
}
document.addEventListener('pointerdown', dismissOutsideScope, true);
document.addEventListener('focusin', dismissOutsideScope);
window.addEventListener('blur', closeScopeMenu);

function navigateScopeMenu(event) {
  const current = document.activeElement;
  if (event.key === 'Tab') {
    closeScopeMenu();
    if (!event.repeat) cyclePackageViews(event.shiftKey);
    return;
  }
  if (event.key === 'Escape') {
    closeScopeMenu();
    focusPackageList();
  } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    adjacentScope(current, event.key === 'ArrowUp').focus({ preventScroll: true });
  } else if ((event.key === 'Enter' || event.key === ' ') && !event.repeat) {
    if (scopeMenu.contains(current)) current.click();
  }
}

syncCompactLayout();
