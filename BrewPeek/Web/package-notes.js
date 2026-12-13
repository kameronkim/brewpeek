const packageNotes = new Map();
const noteDrafts = new Map();
const pendingNoteWrites = new Set();
const notesBridge = window.webkit?.messageHandlers?.packageNotes;
let notesReady = false;
let notesLoadFailed = false;

// Used by shows short names when unique and Homebrew full names for collisions.
function indexUsedByFormulae(formulae) {
  const ids = new Map();
  for (const p of formulae) ids.set(p.name, ids.has(p.name) ? null : key(p));
  for (const p of formulae) {
    const id = key(p);
    ids.set(id.slice('formula:'.length), id);
  }
  return ids;
}

function usedByWithNotes(names) {
  if (!names?.length) return '—';
  const entries = names.map(name => {
    const note = packageNotes.get(usedByFormulaIDs.get(name));
    const annotation = note
      ? `<span class="used-by-note"><span class="sr-only">My note: </span>${esc(note)}</span>`
      : '';
    return `<li>${esc(name)}${annotation}</li>`;
  });
  return `<ul class="used-by-list">${entries.join('')}</ul>`;
}

// The startup cache may predate a newly installed package. Retry only missing IDs.
let deferredDrafts = [];
function restoreNoteDrafts(entries = deferredDrafts, cached) {
  if (!Array.isArray(entries) || !entries.length) return;
  deferredDrafts = [];
  const installed = new Set(allPackages.map(key));
  for (const entry of entries) {
    if (!Array.isArray(entry)) continue;
    const [id, text] = entry;
    if (typeof id !== 'string' || typeof text !== 'string' || text.length > 300) continue;
    if (!installed.has(id)) {
      if (cached) deferredDrafts.push(entry);
      continue;
    }
    noteDrafts.set(id, {text: singleLineNote(text), saving: false});
    state.expanded.add(id);
  }
}

function currentNoteDrafts() {
  return Array.from(noteDrafts, ([id, draft]) => [id, draft.text]).concat(deferredDrafts);
}

function backUpRelaunchDrafts() {
  if (installingAppUpdate && notesBridge) {
    notesBridge.postMessage({action: 'relaunchDrafts', scope: effectiveScope(), drafts: currentNoteDrafts()}).catch(() => {});
  }
}

const singleLineNote = text => text.replace(/[\r\n\u2028\u2029]+/g, ' ');

function visibleNoteEditorTop(focus) {
  if (!focus?.element.matches('.note-editor')) return null;
  const top = focus.element.getBoundingClientRect().top;
  return top >= 0 && top < innerHeight ? top : null;
}

function packageNoteFields(p) {
  const id = key(p), note = packageNotes.get(id), draft = noteDrafts.get(id);
  const former = formerNotes(p);
  let content;
  if (draft) {
    content = `<input type="text" class="note-editor" data-note-action="input" aria-label="My note for ${esc(p.name)}" maxlength="300" value="${esc(draft.text)}"${draft.saving ? ' readonly' : ''}>
      <button class="subtle-btn" data-note-action="save" aria-disabled="${draft.saving}">Save</button>
      <button class="subtle-btn" data-note-action="cancel" aria-disabled="${draft.saving}">Cancel</button>
      ${draft.error ? `<p role="alert">${esc(draft.error)}</p>` : ''}`;
  } else if (notesLoadFailed) {
    content = 'Could not load notes. <button class="subtle-btn" data-note-action="retry">Retry</button>';
  } else if (notesReady) {
    content = (note ? `<p class="note-value">${esc(note)}</p>` : '') +
      `<button class="subtle-btn" data-note-action="edit">${note ? 'Edit note' : 'Add note'}</button>`;
  } else {
    return '';
  }
  const history = former.map(([oldID, text]) =>
    `<div><small>Saved as ${esc(oldID.slice(oldID.indexOf(':') + 1))}</small><p class="note-value">${esc(text)}</p></div>`
  ).join('');
  return field('MY NOTE', content + history, 'full') +
    (note || draft || former.length ? field('DESCRIPTION', esc(packageDescription(p)), true) : '');
}

function formerNotes(p) {
  return (p.formerNoteIDs || []).filter(id => packageNotes.has(id)).map(id => [id, packageNotes.get(id)]);
}

function listNote(p) {
  if (packageNotes.has(key(p))) return packageNotes.get(key(p));
  const former = formerNotes(p);
  return former.length === 1 ? former[0][1] : '';
}

function confirmationNote(id) {
  const note = packageNotes.get(id);
  return `<small class="confirmation-note" data-confirmation-note="${esc(id)}"${note ? '' : ' hidden'}>${esc(note || '')}</small>`;
}

function patchPackageNote(id) {
  for (const p of visiblePackages) {
    const pkgID = key(p);
    const ownNote = pkgID === id || p.formerNoteIDs?.includes(id);
    const open = state.expanded.has(pkgID);
    if (!ownNote && !(open && p.usedBy?.some(name => usedByFormulaIDs.get(name) === id))) continue;
    const cell = document.getElementById('detail-' + encodeURIComponent(pkgID));
    if (ownNote) {
      const description = cell.previousElementSibling.querySelector('.description');
      const note = listNote(p);
      description.classList.toggle('personal-note', Boolean(note));
      description.innerHTML = highlighted(note || packageDescription(p));
    }
    if (open) cell.firstElementChild.innerHTML = detail(p);
  }
}

function refreshPackageNotes(changedID) {
  renderNotesLibrary();
  if (!brewData) return;
  const view = captureInventoryView();
  if (!changedID || pendingSearch) render();
  else if (state.query.trim()) applySearch(changedID);
  else patchPackageNote(changedID);
  restoreInventoryView(view);
  for (const element of document.querySelectorAll('[data-confirmation-note]')) {
    const note = packageNotes.get(element.dataset.confirmationNote);
    element.textContent = note || '';
    element.hidden = !note;
  }
}

async function loadPackageNotes() {
  if (!notesBridge) return;
  try {
    const notes = await notesBridge.postMessage({action: 'load'});
    for (const [id, text] of Object.entries(notes)) packageNotes.set(id, text);
    notesReady = true;
    notesLoadFailed = false;
  } catch {
    notesLoadFailed = true;
  }
  refreshPackageNotes();
}

function refreshNoteEditor(id) {
  const cell = document.getElementById('detail-' + encodeURIComponent(id));
  const pkg = allPackages.find(p => key(p) === id);
  if (!cell || cell.hidden || !pkg) return;
  const focus = captureInventoryFocus();
  cell.firstElementChild.innerHTML = detail(pkg);
  restoreInventoryFocus(focus);
}

function selectNoteControl(id, action) {
  const cell = document.getElementById('detail-' + encodeURIComponent(id));
  cell?.querySelector(`[data-note-action="${action}"]`)?.focus({preventScroll: true});
}

async function savePackageNote(id, text, draft) {
  const original = packageNotes.get(id);
  const write = notesBridge.postMessage({action: 'save', id, text});
  pendingNoteWrites.add(write);
  try {
    const saved = await write;
    if (saved) packageNotes.set(id, saved);
    else {
      packageNotes.delete(id);
      // The full inventory may have restored a deferred editor during the write.
      if (original !== undefined) {
        const untouched = singleLineNote(original);
        deferredDrafts = deferredDrafts.filter(([key, text]) => key !== id || singleLineNote(text) !== untouched);
        if (noteDrafts.get(id)?.text === untouched) noteDrafts.delete(id);
      }
    }
    if (draft && draft === noteDrafts.get(id)) noteDrafts.delete(id);
    backUpRelaunchDrafts();
  } finally {
    pendingNoteWrites.delete(write);
  }
}

$('packages').addEventListener('keydown', event => {
  const input = event.target;
  if (input.dataset.noteAction !== 'input' || event.isComposing || event.keyCode === 229) return;
  if (event.key !== 'Enter' && event.key !== 'Escape') return;
  event.preventDefault();
  if (input.readOnly || event.repeat || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return;
  const action = event.key === 'Enter' ? 'save' : 'cancel';
  input.parentElement.querySelector(`[data-note-action="${action}"]`).click();
});

$('packages').addEventListener('paste', event => {
  const input = event.target;
  if (input.dataset.noteAction !== 'input' || input.readOnly || !event.clipboardData) return;
  const text = event.clipboardData.getData('text/plain');
  const line = singleLineNote(text);
  if (line === text) return;
  event.preventDefault();
  document.execCommand('insertText', false, line);
});

$('packages').addEventListener('input', event => {
  if (event.target.dataset.noteAction !== 'input') return;
  const id = event.target.closest('.detail-row').previousElementSibling.dataset.key;
  noteDrafts.get(id).text = event.target.value;
  backUpRelaunchDrafts();
});

$('packages').addEventListener('click', async event => {
  const button = event.target.closest('button[data-note-action]');
  if (!button) return;
  const id = button.closest('.detail-row').previousElementSibling.dataset.key;
  const action = button.dataset.noteAction;
  const draft = noteDrafts.get(id);
  if (action === 'retry') {
    await loadPackageNotes();
    return;
  }
  if (draft?.saving) return;
  if (action === 'edit') {
    noteDrafts.set(id, {text: singleLineNote(packageNotes.get(id) || ''), saving: false});
    refreshNoteEditor(id);
    selectNoteControl(id, 'input');
    return;
  }
  if (!draft) return;
  if (action === 'cancel') {
    noteDrafts.delete(id);
    backUpRelaunchDrafts();
    refreshNoteEditor(id);
    selectNoteControl(id, 'edit');
    return;
  }
  draft.saving = true;
  draft.error = '';
  refreshNoteEditor(id);
  try {
    await savePackageNote(id, draft.text, draft);
  } catch (error) {
    draft.error = 'Could not save the note. ' + String(error.message || error);
    draft.saving = false;
  }
  const wasSavingHere = document.activeElement?.dataset.noteAction === 'save' &&
    document.activeElement.closest('.detail-row')?.previousElementSibling.dataset.key === id;
  refreshPackageNotes(id);
  if (wasSavingHere) selectNoteControl(id, draft.error ? 'input' : 'edit');
});

loadPackageNotes();
