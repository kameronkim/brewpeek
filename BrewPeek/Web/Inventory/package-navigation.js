function focusPackageList() {
  $('packages').focus({ preventScroll: true });
}

function switchPackageView(next) {
  cancelPendingPosition();
  if (next === 'security') {
    if (state.filter === 'security') next = securityReturnTab;
    else securityReturnTab = state.filter;
  }
  if (next !== state.filter) {
    if (!waitingForSecurityRows()) {
      const view = captureInventoryView(3, { followSelection: true });
      readingPositions.set(state.filter, readingPosition(view));
    }
    state.filter = next;
    const saved = readingPositions.get(next);
    selectedPackageID = saved?.selectedPackageID ?? null;
    render();
    restoreInventoryView({ x: 0, y: 0, anchors: [], ...saved });
  }
  focusPackageList();
}

window.showPackageUpdates = function () {
  if (!$('updates-filter').hidden && !document.querySelector('dialog[open]')) switchPackageView('updates');
};

document.querySelectorAll('[data-filter]').forEach(button => {
  button.onclick = () => switchPackageView(button.dataset.filter);
});

$('switch-view').onclick = event => cyclePackageViews(event.shiftKey);

function cyclePackageViews(reverse) {
  const tabs = [...document.querySelectorAll('.segments [data-filter]:not([hidden])')].map(b => b.dataset.filter);
  const index = tabs.indexOf(state.filter === 'security' ? securityReturnTab : state.filter);
  switchPackageView(tabs[(index + (reverse ? -1 : 1) + tabs.length) % tabs.length]);
}

function moveSelection(direction, page) {
  const table = document.querySelector('.package-table');
  if (!table) return;
  const rows = table.tBodies[0].rows;
  const { top, bottom } = listViewport();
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
  if (page) packageScroller.scrollTop += (target - index) * height;
  const bounds = row.getBoundingClientRect();
  if (bounds.top < top) packageScroller.scrollTop += bounds.top - top;
  else if (bounds.bottom > bottom) packageScroller.scrollTop += bounds.bottom - bottom;
}

$('package-list').addEventListener('focusin', event => {
  const row = event.target.closest('.package-row');
  if (row) selectPackageRow(row);
});

function navigatePackages(event) {
  let source = event.target;
  if (source.matches?.('select.pointer-picker')) {
    focusPackageList();
    source = $('packages');
  }
  const navigating = source === document.body || source === document || source === $('packages') ||
    source.matches?.('.package-button');
  if (event.metaKey) {
    if (!event.shiftKey && event.key.toLowerCase() === 'a' && selectVisibleUpdates()) {
      event.preventDefault();
      return;
    }
    if (navigating && event.key === 'Enter' && !event.shiftKey && !bulk.hidden) {
      event.preventDefault();
      if (!event.repeat) reviewUpdates(bulk, $('packages'));
    }
    return;
  }
  if (event.key === 'Escape' && source.closest?.('.filters, [data-sort]')) {
    event.preventDefault();
    focusPackageList();
    return;
  }
  if (isPickingUpdates() && event.key === 'Escape' && source !== $('search')) {
    event.preventDefault();
    setUpdateSelection(false);
    return;
  }
  if (source === $('search') && event.key === 'Escape') {
    event.preventDefault();
    if (source.value) {
      source.value = '';
      source.dispatchEvent(new Event('input'));
    } else focusPackageList();
    return;
  }
  if (source === $('search') && !event.shiftKey && ['ArrowDown', 'Enter'].includes(event.key)) {
    event.preventDefault();
    if (pendingSearch) applySearch();
    const first = $('package-list').querySelector('.package-row');
    if (!first || event.repeat) return;
    cancelPendingPosition();
    selectPackageRow(first);
    packageScroller.scrollTop = 0;
    focusPackageList();
    if (event.key === 'Enter') {
      if (isPickingUpdates()) toggleUpdate(first);
      else openPackage(selectedPackageID);
    }
    return;
  }
  const moving = ['PageDown', 'PageUp', 'ArrowUp', 'ArrowDown'].includes(event.key);
  if (!navigating && !(source === $('search') && moving)) return;
  if (event.key === 'Tab') {
    event.preventDefault();
    if (!event.repeat) cyclePackageViews(event.shiftKey);
    return;
  }
  const scopeOrSelect = event.code === 'KeyS' || event.key.toLowerCase() === 's';
  if (state.filter === 'all' && scopeOrSelect) {
    event.preventDefault();
    if (!event.repeat) cycleScope(event.shiftKey);
    return;
  }
  if (event.shiftKey) return;
  if (event.key === 'Escape') {
    // Leave list navigation for the ordinary tab order.
    $('search').focus({ preventScroll: true });
    return;
  }
  if (state.filter === 'notes' && (event.code === 'KeyM' || event.key.toLowerCase() === 'm')) {
    event.preventDefault();
    if (!event.repeat) $('manage-notes').click();
    return;
  }
  if (pendingSearch) applySearch();
  if (scopeOrSelect && !isPickingUpdates() && !selectUpdates.hidden && !selectUpdates.disabled) {
    event.preventDefault();
    if (!event.repeat) setUpdateSelection(true);
    return;
  }
  const focusedRow = source.closest?.('.package-row');
  if (focusedRow?.isConnected && focusedRow.dataset.key !== selectedPackageID) selectPackageRow(focusedRow);
  if (moving && (navigating || selectedPackageID)) event.preventDefault();
  if (!selectedPackageID) return;
  if (moving) {
    cancelPendingPosition();
    focusPackageList();
    moveSelection(event.key.endsWith('Down') ? 1 : -1, event.key.startsWith('Page'));
  } else if (event.key === ' ' || event.key === 'Enter' || (!isPickingUpdates() && noteShortcut(event))) {
    event.preventDefault();
    if (event.repeat) return;
    const row = document.querySelector('.package-row.selected');
    const bounds = listViewport();
    if (!row || !rowInView(row.getBoundingClientRect(), bounds)) {
      focusPackageList();
      selectVisibleRow(bounds);
      return;
    }
    if (isPickingUpdates()) return toggleUpdate(row);
    if (event.key === ' ' || noteShortcut(event)) {
      openPackage(selectedPackageID);
      if (noteShortcut(event)) editCurrentNote();
      return;
    }
    if (runningUpdates.has(selectedPackageID)) {
      $('operation-view')?.click();
      return;
    }

    const action = row.querySelector('.action button:enabled:not([aria-disabled="true"])');
    if (action?.hasAttribute('data-update')) reviewUpdates(action, $('packages'));
    else action?.click();
  }
}
