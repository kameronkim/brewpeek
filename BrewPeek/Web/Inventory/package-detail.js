function hasMultipleInstalledVersions(p) {
  return p.type === 'formula' && new Set(p.installedVersions || []).size > 1;
}

function field(label, content, name) {
  const marker = name ? ` data-field="${esc(name)}"` : '';
  return `<div class="detail-field"${marker}><dt>${label}</dt><dd>${content}</dd></div>`;
}
const deprecationReasons = new Map([
  ['deprecated_upstream', 'Deprecated by the upstream project.'],
  ['unsupported', 'No longer supported upstream.'],
  ['unmaintained', 'No longer maintained upstream.'],
  ['does_not_build', 'The package no longer builds.'],
  ['no_license', 'No license is available.'],
  ['repo_archived', 'The upstream repository has been archived.'],
  ['repo_removed', 'The upstream repository has been removed.'],
  ['unreachable', 'The upstream project is no longer reliably reachable.'],
  ['versioned_formula', 'This is a versioned Formula.'],
  ['checksum_mismatch', 'The upstream source checksum has changed.'],
  ['discontinued', 'Discontinued by the upstream project.'],
  ['moved_to_mas', 'Now distributed exclusively through the Mac App Store.'],
  ['no_longer_available', 'No longer available upstream.'],
  ['no_longer_meets_criteria', 'No longer meets Homebrew’s Cask criteria.'],
  ['fails_gatekeeper_check', 'Does not pass the macOS Gatekeeper check.']
]);
function deprecationDetail(p) {
  if (p.deprecated !== true) return '';
  const replacements = [];
  if (p.replacementFormula) replacements.push(esc(p.replacementFormula) + ' · Formula');
  if (p.replacementCask) replacements.push(esc(p.replacementCask) + ' · Cask');
  const reason = deprecationReasons.get(p.deprecationReason) || p.deprecationReason;
  return (reason ? field('DEPRECATION', esc(reason)) : '') +
    (replacements.length ? field('REPLACEMENT', replacements.join('<br>')) : '');
}
function finderLink(path, kind, index) {
  if (!brewData?.snapshotID || !path?.startsWith('/')) return esc(path);
  return `<button type="button" class="finder-link" data-reveal="${kind}" data-index="${index}" title="Show in Finder" aria-label="Show in Finder: ${esc(path)}">${esc(path)}</button>`;
}
function detail(p) {
  let fields =
    deprecationDetail(p) +
    field('TYPE', p.type === 'cask' ? 'Cask' : 'Formula · ' + status(p)) +
    field('CATEGORY', esc(p.category)) +
    field('INSTALLED', esc(p.version)) +
    (p.availableVersion ? field('AVAILABLE', esc(p.availableVersion)) : '') +
    // Keep notes and findings in reach even for packages with many dependencies.
    packageNoteFields(p) + securityDetail(p) +
    field(
      'INSTALL ORIGIN',
      p.direct ? 'Explicitly requested' : 'No direct installation recorded',
      'origin'
    ) +
    field('HOMEPAGE', safeLink(p.homepage)) +
    field('SOURCE TAP', esc(p.tap)) +
    field('DEPENDENCIES', list(p.dependencies)) +
    field('USED BY · INSTALLED FORMULAE', usedByWithNotes(p.usedBy)) +
    field('DISK USAGE', size(p.size)) +
    field('INSTALLED PATH', p.paths?.map((path, i) => finderLink(path, 'paths', i)).join('<br>') || '—');
  if (p.type === 'cask') {
    fields += field(
      'ACTUAL APP',
      p.apps?.length
        ? p.apps
            .map(
              (a, i) =>
                `${esc(a.version)}<br>${finderLink(a.path, 'apps', i)}<br>${size(a.kib == null ? null : a.kib * 1024)}`
            )
            .join('<br>')
        : p.appExpected
          ? 'App bundle not found at the registered location'
          : 'No app bundle expected'
    );
  }
  return `<dl class="details-grid">${fields}</dl>`;
}

const inspector = $('package-detail');
const fieldsPanel = $('package-fields');

function refreshPackageDetail() {
  if (!inspector.open) return;
  const p = packagesByID.get(inspector.dataset.key);
  if (!p) {
    inspector.close();
    return;
  }
  const offset = fieldsPanel.scrollTop;
  $('package-title').textContent = p.name;
  fieldsPanel.innerHTML = `<p>${esc(packageDescription(p))}</p>${detail(p)}`;
  fieldsPanel.scrollTop = offset;
  const edit = inspector.querySelector('[data-note-action=edit]');
  edit.hidden = !notesReady || notesLoadFailed || noteDrafts.has(key(p));
  edit.querySelector('span').textContent = packageNotes.has(key(p)) ? 'Edit note' : 'Add note';
  $('detail-finder').hidden = !fieldsPanel.querySelector('[data-reveal]');
  refreshDetailActions(p);
}

$('detail-finder').onclick = () => {
  const path = fieldsPanel.querySelector('[data-reveal].keyboard-row') ||
    fieldsPanel.querySelector('[data-reveal="apps"]') || fieldsPanel.querySelector('[data-reveal]');
  path?.click();
};

function refreshDetailActions(p) {
  if (!p) return;
  const kind = actionKind(p);
  inspector.dataset.action = kind;
  const disabled = packageChangesBlocked() ? ' disabled' : '';
  const id = esc(key(p));
  const uninstall = p.type === 'cask' || p.direct === true
    ? `<button class="subtle-btn uninstall-btn" data-uninstall="${id}"${disabled}>Uninstall</button>` : '';
  const versions = hasMultipleInstalledVersions(p)
    ? `<button class="subtle-btn" data-version-cleanup="${id}"${disabled}>Manage versions</button>` : '';
  inspector.querySelector('.detail-actions').innerHTML =
    uninstall + versions + packageAction(p, kind, true);
}

function openPackage(id) {
  if (!packagesByID.has(id) || inspector.open || document.querySelector('dialog[open]')) return;
  selectedPackageID = id;
  syncListSelection();
  inspector.dataset.key = id;
  focusPackageList();
  inspector.showModal();
  refreshPackageDetail();
  fieldsPanel.scrollTop = 0;
}

inspector.addEventListener('close', () => {
  if (inspector.open) return;
  fieldsPanel.replaceChildren();
  inspector.querySelector('.detail-actions').replaceChildren();
  delete inspector.dataset.key;
});
$('show-environment').onclick = () => {
  $('environment').showModal();
};
for (const button of document.querySelectorAll('dialog .close')) {
  button.onclick = () => button.closest('dialog').close();
}
$('manage-notes').onclick = () => window.showPackageNotes();
