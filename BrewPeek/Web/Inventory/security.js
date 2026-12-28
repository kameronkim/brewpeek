// Security findings come only from Homebrew's Formula scanner, independently of update availability.
const formulaIdentity = name => name.replace(/^homebrew\/core\//, '');
const securityBadge = '<span class="security-label" title="Security review">SECURITY REVIEW</span>';
const securityFindings = new Map();
let lastSecurityDeliverySequence = 0;

function securityFor(p) {
  return p.type === 'formula' ? securityFindings.get(key(p)) : null;
}

function needsSecurityReview(p) {
  return Boolean(securityFor(p));
}

function waitingForSecurityRows() {
  return state.filter === 'security' && !securityFindings.size && brewData.securityCheck?.status === 'checking';
}

function updateSecurityFindings(check, previousPackages) {
  if (check?.status === 'checking' && previousPackages) {
    // Keep only display entries. The new snapshot still has a pending, empty report.
    for (const id of securityFindings.keys()) {
      const before = previousPackages.get(id);
      const now = packagesByID.get(id);
      if (!now?.id || !before?.id || !before.version || now.version !== before.version || now.tap !== before.tap ||
          JSON.stringify(now.installedVersions) !== JSON.stringify(before.installedVersions)) {
        securityFindings.delete(id);
      }
    }
    return;
  }

  securityFindings.clear();
  const report = ['succeeded', 'incomplete'].includes(check?.status) ? check.report : null;
  if (report?.findings?.length) {
    const findings = new Map(report.findings.map(f => [formulaIdentity(f.formula), f]));
    const missingSBOM = new Set((report.outdated_without_sbom || []).map(formulaIdentity));
    for (const p of brewData.formulae) {
      const name = formulaIdentity(key(p).slice(8));
      const finding = findings.get(name);
      if (finding?.vulnerabilities?.length)
        securityFindings.set(key(p), { finding, missingSBOM: missingSBOM.has(name) });
    }
  }
  if (!securityFindings.size && state.filter === 'security' && check?.status !== 'checking')
    state.filter = securityReturnTab;
}

function securityDetail(p) {
  const entry = securityFor(p);
  if (!entry) return '';
  const { finding, missingSBOM } = entry;
  const notes = [];
  if (hasMultipleInstalledVersions(p)) notes.push('Multiple versions are installed. This report does not confirm that every installed version was scanned.');
  if (missingSBOM) notes.push('Installed source unknown: no SBOM for this old version. Findings may reflect the current Formula recipe.');
  let content = notes.map(esc).join('<br>');
  content += `${content ? '<br><br>' : ''}Reported version: ${esc(finding.version)}`;
  for (const item of finding.vulnerabilities) {
    const url = 'https://osv.dev/vulnerability/' + encodeURIComponent(item.id);
    content += `<div class="security-entry"><strong><a href="${esc(url)}">${esc(item.id)}</a> · <span data-severity="${esc(item.severity)}">${esc(item.severity)}</span></strong></div>`;
  }
  return field('SECURITY · HOMEBREW', content, 'security');
}

function refreshSecurityFilter() {
  const button = $('security-filter');
  const count = securityFindings.size;
  button.hidden = count === 0 && state.filter !== 'security';
  $('search').placeholder = compactLayout.matches && !button.hidden ? 'Search…' : 'Search packages or notes…';
  button.textContent = count ? `Security review · ${count}` : 'Security review';
}

function patchSecurityDetail() {
  if (!inspector.open) return;
  const pkg = packagesByID.get(inspector.dataset.key);
  const fields = fieldsPanel.querySelector('dl');
  if (!pkg || !fields) return;
  const previous = fields.querySelector('[data-field="security"]');
  const content = securityDetail(pkg);
  if (previous) previous.outerHTML = content;
  else if (content) fields.querySelector('[data-field="origin"]').insertAdjacentHTML('beforebegin', content);
}

// Patch security content in place unless the selected filter's membership changes.
function patchSecurityRows() {
  for (const row of document.querySelectorAll('.package-row')) {
    const p = packagesByID.get(row.dataset.key);
    if (!p || p.type !== 'formula') continue;
    const title = row.querySelector('.package-title');
    const label = title.querySelector('.security-label');
    if (!needsSecurityReview(p)) label?.remove();
    else if (!label) title.insertAdjacentHTML('beforeend', securityBadge);
  }
}
window.setSecurityCheck = function (report, snapshotID, deliverySequence) {
  if (brewData?.snapshotID !== snapshotID) return;
  if (!Number.isSafeInteger(deliverySequence) || deliverySequence <= lastSecurityDeliverySequence) return;
  // Do not reset for setInventory: revisiting a snapshot must not revive queued calls.
  lastSecurityDeliverySequence = deliverySequence;
  // Outside Security review a label change cannot remove the anchor row.
  const view = state.filter === 'security' ? captureInventoryView() : captureInventoryView(1);
  const previousFilter = state.filter;
  const wasWaiting = waitingForSecurityRows();
  brewData.securityCheck = report;
  updateSecurityFindings(report);
  let needsRender = state.filter !== previousFilter;
  if (state.filter === 'security') {
    const query = state.query.trim().toLowerCase();
    needsRender ||= wasWaiting !== waitingForSecurityRows() ||
      !sameVisiblePackages(sortedPackages.items.filter(p => matches(p, query, 'all')));
  }
  if (needsRender) render();
  else {
    patchSecurityRows();
    refreshSecurityFilter();
  }
  patchSecurityDetail();
  restoreInventoryView(view);
};
