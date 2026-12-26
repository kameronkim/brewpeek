// Keep one cursor per view. Package IDs include type and Tap, unlike display names.
const readingPositions = new Map();
let selectedPackageID = null;

function resetListPosition() {
  readingPositions.clear();
  selectedPackageID = null;
  scrollTo(0, 0);
}

function selectPackageRow(row) {
  const previous = document.querySelector('.package-row.selected');
  if (previous !== row) {
    previous?.classList.remove('selected');
    previous?.querySelector('.package-button').removeAttribute('aria-current');
  }
  selectedPackageID = row?.dataset.key ?? null;
  if (row) {
    row.classList.add('selected');
    row.querySelector('.package-button').setAttribute('aria-current', 'true');
  }
}

function syncListSelection() {
  const rows = $('package-list').querySelectorAll('.package-row');
  const index = visiblePackages.findIndex(p => key(p) === selectedPackageID);
  selectPackageRow(rows[Math.max(0, index)]);
}

function switchPackageView(next) {
  closeScopeMenu();
  cancelRelaunchPosition();
  if (next === 'security') {
    if (state.filter === 'security') next = securityReturnTab;
    else securityReturnTab = state.filter;
  }
  if (next !== state.filter) {
    const { y, anchors } = captureInventoryView(3);
    readingPositions.set(state.filter, { y, anchors, selectedPackageID });
    state.filter = next;
    const saved = readingPositions.get(next);
    selectedPackageID = saved?.selectedPackageID ?? null;
    render();
    restoreInventoryView({ x: 0, y: saved?.y ?? 0, anchors: saved?.anchors ?? [] });
  }
  $('packages').focus({ preventScroll: true });
}

document.querySelectorAll('[data-filter]').forEach(button => {
  button.onclick = () => switchPackageView(button.dataset.filter);
});

function cyclePackageViews(reverse) {
  const tabs = [...document.querySelectorAll('.segments button:not([hidden])')].map(b => b.dataset.filter);
  const index = tabs.indexOf(state.filter === 'security' ? securityReturnTab : state.filter);
  switchPackageView(tabs[(index + (reverse ? -1 : 1) + tabs.length) % tabs.length]);
}

function moveSelection(direction, page) {
  const table = document.querySelector('.package-table');
  if (!table) return;
  const rows = table.tBodies[0].rows;
  const top = table.tHead.getBoundingClientRect().bottom;
  const summary = $('operation-summary');
  const bottom = summary.hidden ? innerHeight : summary.getBoundingClientRect().top;
  const current = table.querySelector('.selected');
  if (!current) return;
  const rect = current.getBoundingClientRect();
  const height = rect.height;
  const step = Math.max(1, Math.floor((bottom - top) / height));
  let index = current.sectionRowIndex;
  // After wheel scrolling, continue from the visible page rather than a distant selection.
  if (rect.bottom <= top || rect.top >= bottom) {
    index = Math.ceil((top - rows[0].getBoundingClientRect().top) / height);
    if (direction < 0) index += step - 1;
    if (!page) index -= direction;
  }
  const target = Math.max(0, Math.min(rows.length - 1, index + direction * (page ? step : 1)));
  const row = rows[target];
  selectPackageRow(row);
  if (page) scrollBy(0, (target - index) * height);
  const bounds = row.getBoundingClientRect();
  if (bounds.top < top) scrollBy(0, bounds.top - top);
  else if (bounds.bottom > bottom) scrollBy(0, bounds.bottom - bottom);
}

document.addEventListener('keydown', event => {
  if (!brewData || event.defaultPrevented || event.isComposing || event.keyCode === 229 ||
      event.altKey || event.ctrlKey || document.querySelector('dialog[open]')) return;
  const source = event.target;
  const navigating = source === document.body || source === document || source === $('packages') ||
    source.matches?.('.package-button');
  if (event.metaKey) {
    if (navigating && event.key === 'Enter' && !event.shiftKey && !bulk.hidden) {
      event.preventDefault();
      if (!event.repeat) reviewUpdates(bulk, $('packages'));
    }
    return;
  }
  if (source === $('search') && event.key === 'Escape') {
    event.preventDefault();
    if (source.value) {
      source.value = '';
      source.dispatchEvent(new Event('input'));
    } else $('packages').focus({ preventScroll: true });
    return;
  }
  const moving = ['PageDown', 'PageUp', 'ArrowUp', 'ArrowDown'].includes(event.key);
  if (!navigating && !(source === $('search') && moving)) return;
  if (event.key === 'Tab') {
    event.preventDefault();
    if (!event.repeat) cyclePackageViews(event.shiftKey);
    return;
  }
  if (event.shiftKey) return;
  if (event.key === 'Escape') {
    // Leave list navigation for the ordinary tab order.
    $('search').focus({ preventScroll: true });
    return;
  }
  if (pendingSearch) applySearch();
  if (!selectedPackageID) return;
  if (moving) {
    event.preventDefault();
    $('packages').focus({ preventScroll: true });
    moveSelection(event.key.endsWith('Down') ? 1 : -1, event.key.startsWith('Page'));
  } else if (event.key === ' ' || event.key === 'Enter') {
    event.preventDefault();
    if (event.repeat) return;
    const action = document.querySelector('.package-row.selected .action button');
    if (event.key === 'Enter' && runningUpdates.has(selectedPackageID)) $('operation-view')?.click();
    else if (event.key === 'Enter' && action && !action.disabled) {
      if (action.hasAttribute('data-update')) reviewUpdates(action, $('packages'));
      else action.click();
    } else openPackage(selectedPackageID);
  }
});
