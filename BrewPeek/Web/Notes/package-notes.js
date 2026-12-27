const packageNotes = new Map();
const noteDrafts = new Map();
const pendingNoteWrites = new Set();
const notesBridge = window.webkit?.messageHandlers?.packageNotes;
let notesReady = false;
let notesLoadFailed = false;

function usedByWithNotes(formulae) {
  if (!formulae?.length) return '—';
  const entries = formulae.map(({name, id}) => {
    const note = packageNotes.get(id);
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

function packageNoteFields(p) {
  const id = key(p), note = packageNotes.get(id), draft = noteDrafts.get(id);
  const former = formerNotes(p);
  let content;
  if (draft) {
    content = `<input type="text" class="note-editor" data-note-action="input" aria-label="My note for ${esc(p.name)}" maxlength="300" value="${esc(draft.text)}"${draft.saving ? ' readonly' : ''}>
      <button class="subtle-btn" data-note-action="save" aria-disabled="${draft.saving}">Save <kbd>↵</kbd></button>
      <button class="subtle-btn" data-note-action="cancel" aria-disabled="${draft.saving}">Cancel</button>
      ${draft.error ? `<p role="alert">${esc(draft.error)}</p>` : ''}`;
  } else if (notesLoadFailed) {
    content = 'Could not load notes. <button class="subtle-btn" data-note-action="retry">Retry</button>';
  } else if (notesReady) {
    content = note ? `<p class="note-value">${esc(note)}</p>` : former.length ? '' : '—';
  } else {
    return '';
  }
  const history = former.map(([oldID, text]) =>
    `<div><small>Saved as ${esc(oldID.slice(oldID.indexOf(':') + 1))}</small><p class="note-value">${esc(text)}</p></div>`
  ).join('');
  return field('MY NOTE', content + history);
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
  for (const row of document.querySelectorAll('.package-row')) {
    const p = packagesByID.get(row.dataset.key);
    if (!p || (row.dataset.key !== id && !p.formerNoteIDs?.includes(id))) continue;
    const description = row.querySelector('.description');
    const note = listNote(p);
    description.classList.toggle('personal-note', Boolean(note));
    description.innerHTML = highlighted(note || packageDescription(p));
  }
}

function refreshPackageNotes(changedID) {
  renderNotesLibrary();
  if (!brewData) return;
  const rebuild = !changedID || pendingSearch || state.filter === 'notes';
  const patchOnly = !rebuild && !state.query.trim();
  const view = patchOnly ? captureInventoryView(1) : captureInventoryView();
  if (patchOnly) patchPackageNote(changedID);
  else if (rebuild) render();
  else applySearch(changedID);
  if (changedID && state.filter !== 'notes') refreshNoteCount();
  refreshPackageDetail();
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
  if (!inspector.open || inspector.dataset.key !== id) return;
  const focus = captureInventoryFocus();
  refreshPackageDetail();
  restoreInventoryFocus(focus);
}

function selectNoteControl(id, action) {
  if (inspector.open && inspector.dataset.key === id)
    inspector.querySelector(`[data-note-action="${action}"]`)?.focus();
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

function noteShortcut(event) {
  return event.code === 'KeyN' || event.key.toLowerCase() === 'n';
}

function editCurrentNote() {
  inspector.querySelector('[data-note-action=edit]:not([hidden])')?.click();
  inspector.querySelector('.note-editor')?.focus();
}

inspector.addEventListener('keydown', event => {
  if (!event.isComposing && event.keyCode !== 229 && !event.target.matches('input') &&
      !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && noteShortcut(event)) {
    event.preventDefault();
    if (!event.repeat) editCurrentNote();
    return;
  }
  const input = event.target;
  if (input.dataset.noteAction !== 'input' || event.isComposing || event.keyCode === 229) return;
  if (event.key !== 'Enter' && event.key !== 'Escape') return;
  event.preventDefault();
  if (input.readOnly || event.repeat || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return;
  const action = event.key === 'Enter' ? 'save' : 'cancel';
  input.parentElement.querySelector(`[data-note-action="${action}"]`).click();
});

inspector.addEventListener('paste', event => {
  const input = event.target;
  if (input.dataset.noteAction !== 'input' || input.readOnly || !event.clipboardData) return;
  const text = event.clipboardData.getData('text/plain');
  const line = singleLineNote(text);
  if (line === text) return;
  event.preventDefault();
  document.execCommand('insertText', false, line);
});

inspector.addEventListener('input', event => {
  if (event.target.dataset.noteAction !== 'input') return;
  const id = inspector.dataset.key;
  noteDrafts.get(id).text = event.target.value;
  backUpRelaunchDrafts();
});

inspector.addEventListener('click', async event => {
  const button = event.target.closest('button[data-note-action]');
  if (!button) return;
  const id = inspector.dataset.key;
  const action = button.dataset.noteAction;
  const draft = noteDrafts.get(id);
  if (action === 'retry') {
    await loadPackageNotes();
    return;
  }
  if (draft?.saving) return;
  if (action === 'edit') {
    if (draft || button.hidden) return;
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
    $('package-title').focus({ preventScroll: true });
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
  const wasSavingHere = inspector.open && inspector.dataset.key === id &&
    ['input', 'save'].includes(document.activeElement?.dataset.noteAction);
  refreshPackageNotes(id);
  if (!wasSavingHere || !inspector.open || inspector.dataset.key !== id) return;
  if (draft.error) selectNoteControl(id, 'input');
  else $('package-title').focus({ preventScroll: true });
});

loadPackageNotes();
