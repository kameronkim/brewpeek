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
