// Route keys through the same controls and guards as pointer actions.
function dialogClick(event, control) {
  event.preventDefault();
  if (!event.repeat && control?.getClientRects().length && !control.matches(':disabled, [aria-disabled=true]'))
    control.click();
}

function markDialogRow(container, row) {
  container.querySelector('.keyboard-row')?.classList.remove('keyboard-row');
  row?.classList.add('keyboard-row');
  row?.scrollIntoView({ block: 'nearest' });
}

function stepDialogRow(container, rows, direction) {
  const index = rows.findIndex(row => row.classList.contains('keyboard-row'));
  const next = index < 0 ? (direction > 0 ? 0 : rows.length - 1) : index + direction;
  markDialogRow(container, rows[Math.max(0, Math.min(next, rows.length - 1))]);
}

function scrollDialog(event, panel) {
  const page = panel.clientHeight;
  const distances = { ArrowDown: 40, ArrowUp: -40, PageDown: page, PageUp: -page,
    Home: -panel.scrollHeight, End: panel.scrollHeight };
  if (!Object.hasOwn(distances, event.key)) return;
  event.preventDefault();
  panel.scrollTop += distances[event.key];
}

function selectAllVersions() {
  if (updateMode !== 'confirming' || currentRequest.kind !== 'version-cleanup' ||
      !$('confirm').open || $('notice').open) return false;
  const choices = $('confirm-list').querySelectorAll('[data-remove-version]:enabled');
  for (const choice of choices) choice.checked = true;
  choices[0]?.dispatchEvent(new Event('change', { bubbles: true }));
  return true;
}

// Measure the actual rows between choices, including wrapped versions and protected kegs.
function versionPageStep(rows, height, direction) {
  const index = rows.findIndex(row => row.classList.contains('keyboard-row'));
  if (index < 0) return direction;
  const current = rows[index];
  let step = direction;
  for (let i = index + direction; rows[i]; i += direction) {
    const next = rows[i];
    const span = direction > 0
      ? next.offsetTop + next.offsetHeight - current.offsetTop
      : current.offsetTop + current.offsetHeight - next.offsetTop;
    if (span > height) break;
    step = i - index;
  }
  return step;
}

function confirmationKey(event, key) {
  if (event.metaKey) {
    if (key === 'a' && selectAllVersions()) event.preventDefault();
    if (key === 'Enter' && updateMode === 'confirming') dialogClick(event, $('start'));
    return;
  }
  if (key === 'Enter') return event.preventDefault();
  if (updateMode === 'check-failed') {
    if (key === 'q') return dialogClick(event, $('quit-update-apps'));
    if (key === 'r') return dialogClick(event, $('retry-plan'));
    return scrollDialog(event, $('confirm-error'));
  }
  if (updateMode !== 'confirming') return;
  const list = $('confirm-list');
  if (currentRequest.kind === 'version-cleanup') {
    if (key === ' ') return dialogClick(event, list.querySelector('.keyboard-row input'));
    if (['ArrowDown','ArrowUp','PageDown','PageUp','Home','End'].includes(key)) {
      event.preventDefault();
      const rows = [...list.querySelectorAll('input:enabled')].map(input => input.closest('tr'));
      if (rows.length) {
        const panel = list.closest('.confirm-scroll');
        const header = panel.querySelector('thead').offsetHeight;
        panel.style.scrollPaddingTop = header + 'px';
        const steps = { ArrowDown: 1, ArrowUp: -1, Home: -rows.length, End: rows.length };
        const step = steps[key] ?? versionPageStep(rows, panel.clientHeight - header, key === 'PageDown' ? 1 : -1);
        return stepDialogRow(list, rows, step);
      }
    }
  }
  if (key === ' ') return event.preventDefault();
  scrollDialog(event, document.querySelector('.confirm-scroll'));
}

function detailKey(event, key) {
  if (event.metaKey) {
    if (key === 'Backspace' || key === 'Delete') dialogClick(event, inspector.querySelector('[data-uninstall]'));
    return;
  }
  if (key === 'Enter') return dialogClick(event, inspector.querySelector('[data-update], [data-enqueue], [data-dequeue]'));
  if (key === 'v') return dialogClick(event, inspector.querySelector('[data-version-cleanup]'));
  if (key === 'r') return dialogClick(event, inspector.querySelector('[data-note-action="retry"]'));
  if (key === 'f') return dialogClick(event, $('detail-finder'));
  if (key === 'ArrowLeft' || key === 'ArrowRight') {
    event.preventDefault();
    return stepDialogRow(fieldsPanel, [...fieldsPanel.querySelectorAll('a, [data-reveal]')], key === 'ArrowRight' ? 1 : -1);
  }
  if (key === ' ') return dialogClick(event, fieldsPanel.querySelector('.keyboard-row'));
  scrollDialog(event, fieldsPanel);
}

function operationKey(event, key, panel) {
  if (event.metaKey) return;
  if (key === 'ArrowUp' || key === 'ArrowDown') {
    const rows = [...panel.querySelectorAll('summary, button:not(.close):enabled')].filter(row => row.getClientRects().length);
    if (rows.length) {
      event.preventDefault();
      return stepDialogRow(panel, rows, key === 'ArrowDown' ? 1 : -1);
    }
  }
  const selected = panel.querySelector('.keyboard-row');
  if (key === 'Enter' || key === ' ') return dialogClick(event, selected);
  const details = selected?.closest('details[open]');
  const content = details?.querySelector('pre, .bounded-list');
  scrollDialog(event, content && content.scrollHeight > content.clientHeight ? content : panel);
}

document.addEventListener('keydown', event => {
  if (event.defaultPrevented || event.isComposing || event.keyCode === 229 || event.ctrlKey || event.altKey) return;
  if (event.key === 'Tab' && !event.metaKey && document.querySelector('dialog[open]')) return event.preventDefault();
  const dialog = event.target.closest?.('dialog[open]');
  if (!dialog || dialog !== document.activeElement.closest('dialog[open]')) return;
  if (event.shiftKey || event.key === 'Escape') return;
  const key = event.code?.startsWith('Key') ? event.code.slice(3).toLowerCase() : event.key;
  if (dialog === notesDialog) return libraryKey(event, key);
  if (event.target.matches('input:not([type=checkbox]), textarea, [contenteditable]')) return;
  if (dialog === inspector) return detailKey(event, key);
  if (dialog === $('confirm')) return confirmationKey(event, key);
  if (dialog === $('operation-panel')) return operationKey(event, key, dialog);
  if (dialog === $('notice')) {
    if (key === 'Enter') return dialogClick(event, event.metaKey ? $('schedule-quit') : $('notice-ok'));
    if (!event.metaKey && key === ' ') return dialogClick(event, $('notice-reopen'));
  }
  if (event.metaKey) return;
  if (dialog === $('environment') && key === 'g') return dialogClick(event, $('project-link'));
  if (dialog === $('environment') && key === 'r') return dialogClick(event, $('available-release'));
  scrollDialog(event, dialog);
});
