// A selection is local to Updates. Only the native queue persists across operations.
let pickedUpdates = null;
const selectUpdates = $('select-updates');

function isPickingUpdates() {
  return state.filter === 'updates' && pickedUpdates !== null;
}

function setUpdateSelection(enabled) {
  pickedUpdates = enabled ? new Set() : null;
  render();
  focusPackageList();
}

selectUpdates.onclick = () => setUpdateSelection(!pickedUpdates);

function selectableUpdate(id) {
  return packagesByID.get(id)?.availableVersion && !runningUpdates.has(id) && !queuedUpdates.has(id);
}

function toggleUpdate(row) {
  const id = row.dataset.key;
  if (!selectableUpdate(id)) return;
  if (!pickedUpdates.delete(id)) pickedUpdates.add(id);
  syncUpdateSelection();
  focusPackageList();
}

function pickVisible(checked) {
  for (const p of visiblePackages) {
    const id = key(p);
    if (!selectableUpdate(id)) continue;
    if (checked) pickedUpdates.add(id);
    else pickedUpdates.delete(id);
  }
  syncUpdateSelection();
  focusPackageList();
}

window.selectPackageItems = function () {
  return selectAllVersions() || selectVisibleUpdates();
};

function selectVisibleUpdates() {
  if (!isPickingUpdates() || document.querySelector('dialog[open]') ||
      document.activeElement.matches('input:not([type=checkbox]), textarea, [contenteditable]')) return false;
  if (pendingSearch) applySearch();
  pickVisible(true);
  return true;
}

function syncUpdateSelection() {
  selectUpdates.hidden = state.filter !== 'updates';
  const selecting = isPickingUpdates();
  // A refresh can invalidate selections even while another tab is visible.
  if (pickedUpdates) {
    for (const id of pickedUpdates) if (!selectableUpdate(id)) pickedUpdates.delete(id);
  }
  const queue = !selectUpdates.hidden && showsQueueAction();
  const list = $('package-list');
  list.classList.toggle('picking', selecting);
  selectUpdates.disabled = !selecting && !queue && packageChangesBlocked();
  if (selectUpdates.getAttribute('aria-pressed') !== String(selecting)) {
    selectUpdates.setAttribute('aria-pressed', String(selecting));
    selectUpdates.innerHTML = selecting ? 'Cancel <kbd>esc</kbd>' : 'Select <kbd>S</kbd>';
  }

  if (selecting) {
    let eligible = 0, checked = 0;
    for (const row of list.querySelectorAll('.package-row')) {
      const id = row.dataset.key;
      const available = !!selectableUpdate(id);
      const chosen = pickedUpdates.has(id);
      const button = row.querySelector('.package-button');
      button.setAttribute('aria-checked', String(chosen));
      button.setAttribute('aria-disabled', String(!available));
      if (available) eligible++;
      if (chosen) checked++;
    }
    const all = $('pick-all');
    if (all) {
      all.disabled = !eligible;
      all.checked = eligible > 0 && eligible === checked;
      all.indeterminate = checked > 0 && checked < eligible;
      all.onchange = () => pickVisible(all.checked);
    }
  }

  const hasTargets = selecting ? pickedUpdates.size > 0 : !queue || allPackages.some(p => selectableUpdate(key(p)));
  const count = selecting ? pickedUpdates.size : 'all';
  const label = (queue ? 'Queue' : 'Update') + (count ? ' ' + count : '');
  bulk.querySelector('span').textContent = label;
  bulk.title = label + ' (⌘↵)';
  bulk.disabled = !hasTargets || (queue ? !canEnqueue() : packageChangesBlocked());
}
