// Keep one cursor per view. Package IDs include type and Tap, unlike display names.
const readingPositions = new Map();
let selectedPackageID = null;
const packageScroller = $('packages');
let pendingPosition = null;

function resetListPosition({ currentViewOnly = false } = {}) {
  cancelPendingPosition();
  if (currentViewOnly) readingPositions.delete(state.filter);
  else readingPositions.clear();
  selectedPackageID = null;
  packageScroller.scrollTop = 0;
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

function listViewport() {
  const bounds = packageScroller.getBoundingClientRect();
  const header = packageScroller.querySelector('thead');
  return { top: header?.getBoundingClientRect().bottom ?? bounds.top, bottom: bounds.bottom };
}

function rowInView(rect, { top, bottom }) {
  const center = rect.top + rect.height / 2;
  return center >= top && center < bottom;
}

function selectVisibleRow(bounds, preferredTop = bounds.top) {
  let nearest;
  let distance = Infinity;
  for (const row of $('package-list').querySelectorAll('.package-row')) {
    const rect = row.getBoundingClientRect();
    if (rect.top >= bounds.bottom) break;
    if (!rowInView(rect, bounds)) continue;
    const offset = Math.abs(rect.top - preferredTop);
    if (offset < distance) {
      nearest = row;
      distance = offset;
    }
  }
  if (nearest) selectPackageRow(nearest);
}

function captureInventoryView(maxAnchors = Infinity, { followSelection = state.filter === 'security', trigger } = {}) {
  const selected = document.querySelector('.package-row.selected')?.getBoundingClientRect();
  const view = { filter: state.filter, order: sortedPackages?.order, selectedPackageID, selectedTop: selected?.top,
    x: packageScroller.scrollLeft, y: packageScroller.scrollTop, anchors: [], focus: captureInventoryFocus(trigger) };
  if (view.y <= 0) return view;
  // Sorting can move the selected row far from its former neighbours.
  if (followSelection && selectedPackageID && selected && rowInView(selected, listViewport())) {
    view.anchors.push({ key: selectedPackageID, top: selected.top });
    return view;
  }
  const bounds = listViewport();
  const rows = [...document.querySelectorAll('.package-row')];
  const visible = row => {
    const rect = row.getBoundingClientRect();
    return rect.bottom > bounds.top && rect.top < bounds.bottom;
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
  const view = { selectedPackageID, x: Number(saved.x) || 0, y: Number(saved.y) || 0,
    anchors: Array.isArray(saved.anchors) ? saved.anchors.filter(a => Number.isFinite(a?.top)) : [] };
  if (view.anchors.length || view.selectedPackageID) deferPosition(view);
  return view;
}

// Keep only list coordinates and identity while filtered rows are unavailable.
function readingPosition({ x, y, anchors, selectedPackageID, selectedTop, order }) {
  return { x, y, anchors, selectedPackageID, selectedTop, order };
}

function deferPosition(view) {
  pendingPosition = { filter: state.filter, view: readingPosition(view) };
}

function cancelPendingPosition() {
  pendingPosition = null;
}
const scrollKeys = new Set(['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' ']);
document.addEventListener('keydown', event => {
  if (pendingPosition && scrollKeys.has(event.key) && !ignoreKey(event) &&
      !event.target.closest?.('dialog, input, textarea, select, [contenteditable]')) cancelPendingPosition();
}, true);
for (const event of ['wheel', 'pointerdown', 'input']) {
  document.addEventListener(event, e => {
    if (!e.target.closest?.('dialog')) cancelPendingPosition();
  }, { capture: true, passive: true });
}
packageScroller.addEventListener('scroll', () => {
  if (pendingPosition && packageScroller.scrollTop !== pendingPosition.y) cancelPendingPosition();
});

function restoreInventoryView(view) {
  // The last update or finding may have disappeared during a refresh.
  if (view.filter && view.filter !== state.filter) {
    const saved = readingPositions.get(state.filter);
    view = { focus: view.focus, x: 0, y: 0, anchors: [], ...saved };
    selectedPackageID = view.selectedPackageID ?? null;
    syncListSelection();
  }
  if (pendingPosition && pendingPosition.filter !== state.filter) cancelPendingPosition();
  const waitingForSecurity = waitingForSecurityRows();
  if (!pendingPosition && waitingForSecurity && view.selectedPackageID) deferPosition(view);
  if (waitingForSecurity && pendingPosition) {
    // The user may leave before the scan completes. Keep no DOM or report references.
    readingPositions.set(state.filter, pendingPosition.view);
  }
  const waitingForNotes = (state.query.trim() || state.filter === 'notes') && !notesReady && !notesLoadFailed;
  if (pendingPosition && !waitingForSecurity && !waitingForNotes) {
    view = { ...pendingPosition.view, focus: view.focus };
    cancelPendingPosition();
  }

  // A reordered first page starts with its new first row, including on tab return and resize.
  if (view.y <= 0 && view.order && view.order !== sortedPackages?.order) {
    selectPackageRow($('package-list').querySelector('.package-row'));
    view = { ...view, selectedPackageID, anchors: [] };
  }

  let y = view.y;
  if (view.anchors.length) {
    const rows = new Map([...document.querySelectorAll('.package-row')].map(r => [r.dataset.key, r]));
    const anchor = view.anchors.find(a => rows.has(a.key));
    if (anchor) y = packageScroller.scrollTop + rows.get(anchor.key).getBoundingClientRect().top - anchor.top;
  }
  packageScroller.scrollTop = y;
  if (pendingPosition) pendingPosition.y = packageScroller.scrollTop;
  else if (view.selectedPackageID && view.selectedPackageID !== selectedPackageID) {
    const row = document.querySelector(`.package-row[data-key="${CSS.escape(view.selectedPackageID)}"]`);
    if (row) selectPackageRow(row);
    else selectVisibleRow(listViewport(), view.selectedTop);
  }
  restoreInventoryFocus(view.focus);
}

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
