const notesDialog = $('notes-library');
const notesList = $('notes-list');
const notesSearch = $('notes-search');
let confirmNoteID = null;
let deletingNote = false;
let noteDeleteError = '';

// setInventory replaces allPackages when installed identities or former names change.
const installedNoteIndexes = new WeakMap();
function installedPackagesForNotes() {
  const cached = installedNoteIndexes.get(allPackages);
  if (cached) return cached;
  const installed = new Map();
  for (const pkg of allPackages) {
    installed.set(key(pkg), pkg);
    for (const formerID of pkg.formerNoteIDs || []) {
      if (!installed.has(formerID)) installed.set(formerID, pkg);
    }
  }
  installedNoteIndexes.set(allPackages, installed);
  return installed;
}

function renderNotesLibrary() {
  if (!notesDialog.open) return;
  const selected = notesList.querySelector('.keyboard-row')?.dataset.noteId;
  const installed = installedPackagesForNotes();
  const query = notesSearch.value.trim().toLowerCase();
  const entries = [...packageNotes].filter(([id, text]) => {
    const pkg = installed.get(id);
    return [id, pkg && key(pkg), pkg?.displayName, text].some(value => value?.toLowerCase().includes(query));
  }).sort(([a], [b]) => a.split(':')[1].localeCompare(b.split(':')[1]) || a.localeCompare(b));

  if (confirmNoteID && !entries.some(([id]) => id === confirmNoteID)) confirmNoteID = null;
  notesList.innerHTML = entries.map(([id, text]) => {
    const [type, name] = id.split(':');
    const label = type === 'cask' ? 'Cask' : 'Formula';
    const pkg = installed.get(id);
    let status = '';
    if (!pkg) status = 'Not installed';
    else if (key(pkg) !== id) status = 'Now ' + key(pkg).split(':')[1];
    const actionID = 'note-actions-' + encodeURIComponent(id);
    const disabled = deletingNote || noteDrafts.get(id)?.saving ? ' disabled' : '';
    const button = (action, title, aria) =>
      `<button class="subtle-btn" id="${actionID}-${action}" data-action="${action}" aria-label="${esc(aria)}"${disabled}>${title}</button>`;
    const confirming = confirmNoteID === id;
    return `<li data-note-id="${esc(id)}"><div><strong>${esc(name)}</strong><small>${label}</small>${status ? `<small>${esc(status)}</small>` : ''}
      <p class="note-value">${esc(text)}</p></div>
      ${confirming ? `<div class="note-confirm"><span>Delete the note for ${esc(name)}?</span>
        <div class="note-confirm-actions">
          ${button('cancel','Cancel','Cancel deletion')}
          ${button('delete','Delete note','Confirm deletion of note for ' + label + ' ' + name)}
        </div></div>`
        : button('ask','Delete note','Delete note for ' + label + ' ' + name)}</li>`;
  }).join('');
  let status;
  if (notesLoadFailed) status = 'Could not load notes.';
  else if (!notesReady) status = 'Loading notes…';
  else if (!packageNotes.size) status = 'No saved notes.';
  else if (!entries.length) status = 'No matching notes.';
  else status = entries.length + (entries.length === 1 ? ' note' : ' notes');
  $('notes-status').textContent = noteDeleteError || status;
  $('notes-retry').hidden = !notesLoadFailed;
  $('notes-done').disabled = deletingNote;
  notesSearch.readOnly = deletingNote;
  const current = confirmNoteID || selected;
  if (current) [...notesList.children].find(row => row.dataset.noteId === current)?.classList.add('keyboard-row');
}

window.showPackageNotes = function () {
  if (document.querySelector('dialog[open]:not(#package-detail)')) return;
  confirmNoteID = null;
  noteDeleteError = '';
  notesList.replaceChildren();
  notesSearch.value = '';
  notesDialog.showModal();
  renderNotesLibrary();
  notesList.scrollTop = 0;
  notesSearch.focus({preventScroll:true});
};

notesSearch.oninput = () => {
  markDialogRow(notesList, null);
  confirmNoteID = null;
  noteDeleteError = '';
  renderNotesLibrary();
};
$('notes-done').onclick = () => notesDialog.close();
$('notes-retry').onclick = async () => {
  $('notes-retry').disabled = true;
  await loadPackageNotes();
  $('notes-retry').disabled = false;
};
function dismissNotes(event) {
  event.preventDefault();
  if (deletingNote || event.repeat) return;
  if (confirmNoteID) notesList.querySelector('[data-action="cancel"]')?.click();
  else notesDialog.close();
}

notesDialog.addEventListener('cancel', dismissNotes);

notesList.onclick = async event => {
  const button = event.target.closest('button[data-action]');
  if (!button || button.disabled || deletingNote) return;
  const id = button.closest('li').dataset.noteId;
  noteDeleteError = '';
  if (button.dataset.action === 'ask' || button.dataset.action === 'cancel') {
    confirmNoteID = button.dataset.action === 'ask' ? id : null;
    renderNotesLibrary();
    $('notes-title').focus({preventScroll:true});
    markDialogRow(notesList, [...notesList.children].find(row => row.dataset.noteId === id));
    return;
  }
  if (confirmNoteID !== id) return;
  deletingNote = true;
  renderNotesLibrary();
  try {
    await savePackageNote(id, '');
    confirmNoteID = null;
  } catch {
    noteDeleteError = 'Could not delete the note. Try again.';
  }
  deletingNote = false;
  refreshPackageNotes(id);
  if (notesDialog.open) (confirmNoteID ? $('notes-title') : notesSearch).focus({preventScroll:true});
};

function libraryKey(event, key) {
  if (deletingNote) return;
  if (confirmNoteID) {
    if (event.metaKey && key === 'Enter') dialogClick(event, notesList.querySelector('[data-action=delete]'));
    else if (key === 'Enter' || key === ' ') event.preventDefault();
    return;
  }
  const searching = event.target === notesSearch;
  if (event.metaKey) {
    if (!searching && (key === 'Backspace' || key === 'Delete'))
      dialogClick(event, notesList.querySelector('.keyboard-row [data-action=ask]'));
    return;
  }
  if (key === 'ArrowDown' || key === 'ArrowUp') {
    event.preventDefault();
    const rows = [...notesList.children];
    if (!rows.length || (key === 'ArrowUp' && (searching || rows[0].classList.contains('keyboard-row')))) {
      markDialogRow(notesList, null);
      return notesSearch.focus({ preventScroll: true });
    }
    $('notes-title').focus({ preventScroll: true });
    return stepDialogRow(notesList, rows, key === 'ArrowDown' ? 1 : -1);
  }
  if (key === 'Enter' && notesLoadFailed) return dialogClick(event, $('notes-retry'));
  if (key === 'PageUp' || key === 'PageDown') scrollDialog(event, notesList);
}
