let pendingCancelFocus = null;

function lockBackground() {
  if (popupScroll) return;
  popupReturnFocus ||= captureInventoryFocus();
  popupScroll = { x: scrollX, y: scrollY, editorTop: visibleNoteEditorTop(popupReturnFocus) };
  document.documentElement.classList.add('modal-open');
  document.body.classList.add('modal-open');
}
function unlockBackground() {
  if (!popupScroll || document.querySelector('dialog[open]')) return;
  const saved = popupScroll;
  popupScroll = null;
  document.documentElement.classList.remove('modal-open');
  document.body.classList.remove('modal-open');
  restoreInventoryFocus(popupReturnFocus);
  // Background results can shift the editor while focus is inside the dialog.
  const editor = document.activeElement;
  if (saved.editorTop != null && editor?.matches('.note-editor')) {
    saved.y = scrollY + editor.getBoundingClientRect().top - saved.editorTop;
  }
  scrollTo(saved.x, saved.y);
  if (updateMode === 'cancelling' && popupReturnFocus) {
    pendingCancelFocus = { origin: popupReturnFocus, interim: document.activeElement };
  }
  popupReturnFocus = null;
  if (operationScrollPending) scrollOperationIntoView();
}
function restoreCancelledFocus() {
  if (!pendingCancelFocus) return;
  const { origin, interim } = pendingCancelFocus;
  pendingCancelFocus = null;
  // Preparation can finish after the dialog closes. Respect any new user focus.
  if (!document.querySelector('dialog[open]') && document.activeElement === interim)
    restoreInventoryFocus(origin);
}
for (const dialog of document.querySelectorAll('dialog')) {
  dialog.addEventListener('close', unlockBackground);
  dialog.addEventListener('keydown', (event) => {
    if (event.key !== 'Tab' || event.altKey || event.ctrlKey || event.metaKey) return;
    const buttons = [...dialog.querySelectorAll('button:not(:disabled), input:not(:disabled)')].filter(
      (button) => button.getClientRects().length
    );
    if (!buttons.length) return;
    const index = buttons.indexOf(document.activeElement);
    // WKWebView otherwise includes the web view itself when wrapping a dialog.
    if (index < 0 || (event.shiftKey ? index === 0 : index === buttons.length - 1)) {
      event.preventDefault();
      buttons[event.shiftKey ? buttons.length - 1 : 0].focus({ preventScroll: true });
    }
  });
}
function showNotice(title, copy, command = '', kind = 'info') {
  // Native close prevention can arrive while the confirmation is open.
  $('notice').dataset.kind = kind;
  $('notice-title').textContent = title;
  $('notice-copy').textContent = copy;
  $('notice-command').textContent = command;
  $('notice-command').hidden = !command;
  $('notice-reopen-option').hidden = true;
  $('schedule-quit').hidden = kind !== 'update-quit';
  $('notice-ok').textContent = kind === 'update-quit' ? 'Keep open' : 'OK';
  lockBackground();
  if (!$('notice').open) $('notice').showModal();
}
$('notice-ok').onclick = () => {
  if ($('notice').dataset.kind === 'update-quit')
    postUpdate({ action: 'cancelScheduledQuit', requestID: activeRequest });
  $('notice').close();
};
$('notice').addEventListener('cancel', (event) => {
  if ($('notice').dataset.kind !== 'update-quit') return;
  event.preventDefault();
  $('notice-ok').click();
});
$('schedule-quit').onclick = () => {
  postUpdate({ action: 'scheduleQuit', requestID: activeRequest, reopen: $('notice-reopen').checked });
  $('notice').close();
};
$('notice').addEventListener('close', () => {
  if ($('notice').open) return;
  for (const id of ['notice-title', 'notice-copy', 'notice-command']) $(id).textContent = '';
});
function finishNotice() {
  if ($('notice').open && $('notice').dataset.kind === 'update-quit') $('notice').close();
  if ($('notice').open && $('notice').dataset.kind === 'exit') {
    $('notice-title').textContent = 'Operation finished';
    $('notice-copy').textContent =
      'Homebrew is no longer running. You can close BrewPeek or review the results.';
  }
}

function setConfirmState(mode) {
  delete $('confirm').dataset.issue;
  $('quit-update-apps').hidden = true;
  $('confirm').dataset.operation = operationKind;
  document.querySelector('.confirm-heading .eyebrow').textContent = operationKind === 'trust' ? 'PACKAGE TRUST' : operationKind === 'version-cleanup' ? 'VERSION CLEANUP' : operationKind.startsWith('cleanup') ? 'DEPENDENCY CLEANUP' : operationKind === 'uninstall' ? 'PACKAGE UNINSTALL' : 'PACKAGE UPDATE';
  $('start').disabled = false;
  $('start').textContent = operationKind === 'uninstall' ? 'Uninstall' : 'Update';
  document.querySelector('.confirm-bottom > p').textContent = operationKind === 'uninstall' ? 'Settings and support files may remain.' : 'Homebrew may also update related packages.';
  document.querySelector('.confirm-scroll').setAttribute('aria-label', operationKind === 'trust' ? 'Packages requiring trust' : operationKind === 'version-cleanup' ? 'Installed versions' : operationKind.startsWith('cleanup') ? 'Remaining dependencies' : operationKind === 'uninstall' ? 'Packages to uninstall' : 'Packages to update');
  $('confirm').dataset.state = mode;
  document.querySelector('.confirm-scroll').hidden = mode !== 'confirming';
  document.querySelector('.confirm-bottom > p').hidden = mode !== 'confirming';
  $('confirm-error').hidden = mode !== 'check-failed';
  $('start').hidden = mode !== 'confirming';
  $('retry-plan').hidden = mode !== 'check-failed';
  $('cancel').disabled = false;
  $('cancel').textContent = mode === 'check-failed' ? 'Close' : 'Cancel';
  lockBackground();
  if (!$('confirm').open) $('confirm').showModal();
}
function showChecking(message) {
  setUpdateMode('checking');
  $('confirm-title').textContent = message || 'Checking changes…';
  $('confirm-copy').textContent =
    operationKind === 'version-cleanup' ? 'Checking old versions…' : operationKind.startsWith('cleanup') ? 'Checking remaining dependencies…' : operationKind === 'uninstall'
      ? 'Checking package and dependencies…'
      : 'Checking packages and dependencies…';
  setConfirmState('checking');
  $('confirm-title').focus({ preventScroll: true });
}
function showCheckError({
  message, runningApps = [], runningAppCount = runningApps.length, runningAppsChanged = false,
  retryUpdateToken: token = null, quitToken = null, quitStatus = null
}) {
  retryUpdateToken = operationKind === 'update' ? token : null;
  updatePlan = null;
  setUpdateMode('check-failed');
  setConfirmState('check-failed');
  if (quitStatus || runningApps.length) {
    $('confirm').dataset.issue = 'running-apps';
    $('quit-update-apps').dataset.quitToken = quitToken || '';
    $('quit-update-apps').hidden = !retryUpdateToken || !quitToken;
    $('quit-update-apps').disabled = !quitToken;
    $('quit-update-apps').textContent = runningAppCount === 1 ? 'Quit app' : 'Quit apps';
    if (quitStatus === 'closed') {
      $('confirm-title').textContent = 'Apps closed';
      $('confirm-copy').textContent = 'Retry to continue the update.';
    } else if (quitStatus === 'requested') {
      $('confirm-title').textContent = 'Quit requested';
      $('confirm-copy').textContent = 'Save any open work and wait for the apps to close, then retry.';
    } else {
      $('confirm-title').textContent = runningAppsChanged ? 'Running apps changed' : 'Close apps to continue';
      $('confirm-copy').textContent = quitStatus === 'manual' ? 'Close the apps below manually, then retry.'
        : `Quit the apps below, then retry the ${operationKind === 'uninstall' ? 'uninstall' : 'update'}.`;
    }
    $('confirm-error').hidden = !runningApps.length;
    $('confirm-error').innerHTML = runningApps.length ?
      `<ul class="running-apps" aria-label="Apps to close">${runningApps.map((name) => `<li><strong>${esc(name)}</strong><span>Running</span></li>`).join('')}</ul>` : '';
  } else {
    $('confirm-title').textContent = operationKind === 'version-cleanup' ? 'Could not review versions' : operationKind === 'cleanup-discard' ? 'Could not discard cleanup' : operationKind === 'cleanup' ? 'Could not prepare cleanup' : operationKind === 'uninstall' ? 'Could not prepare uninstall' : 'Could not check updates';
    $('confirm-copy').textContent = 'Review the details and try again.';
    $('confirm-error').innerHTML = `<pre>${esc(message)}</pre>`;
  }
  $('retry-plan').focus({ preventScroll: true });
}
function showPlan(plan, changed) {
  retryUpdateToken = null;
  updatePlan = plan;
  operationKind = plan.operation || 'update';
  setUpdateMode('confirming');
  setConfirmState('confirming');
  const confirmHeaders = document.querySelectorAll('.confirm-table th');
  const confirmColumns = document.querySelectorAll('.confirm-table col');
  confirmHeaders[2].hidden = false;
  confirmColumns.forEach((column, i) => {
    column.hidden = false;
    column.style.width = [26, 37, 37][i] + '%';
  });
  if (operationKind === 'cleanup-discard') {
    cleanupTaskID = plan.recoveryID;
    $('confirm-title').textContent = 'Discard pending cleanup?';
    $('confirm-copy').textContent = 'This removes the saved cleanup task. Installed packages stay on this Mac.';
    document.querySelector('.confirm-scroll').hidden = true;
    document.querySelector('.confirm-bottom > p').hidden = true;
    $('start').textContent = 'Discard task';
    $('confirm-title').focus({preventScroll: true});
    return;
  }
  if (operationKind === 'trust') {
    requestedKeys = plan.keys;
    document.querySelector('.confirm-heading .eyebrow').textContent = 'PACKAGE TRUST';
    $('confirm-title').textContent = 'Trust these packages?';
    $('confirm-copy').textContent = (changed ? 'The trust targets changed. Review them again. ' : '') + 'Homebrew will save trust for each listed package. This changes Homebrew trust settings; no package update will start.';
    const headers = document.querySelectorAll('.confirm-table th');
    headers[0].textContent = 'Package'; headers[1].textContent = 'Source'; headers[2].textContent = 'Trust';
    $('confirm-list').innerHTML = plan.packages.map(p => `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(p.type)}</small></td><td>${esc(p.source)}</td><td>${p.trust === 'tap' ? 'Tap only' : 'Not trusted'}</td></tr>`).join('');
    $('start').textContent = 'Trust packages';
    document.querySelector('.confirm-bottom > p').textContent = 'Only the listed packages will be trusted. You will review updates separately.';
    return;
  }
  if (operationKind === 'version-cleanup') {
    const count = plan.packages.filter(p => p.removable).length;
    $('confirm-title').textContent = count ? 'Remove old versions?' : 'No versions to remove';
    $('confirm-copy').textContent = (changed ? 'Installed versions changed. Review them again. ' : '') + 'Choose the versions to remove. Current, linked, pinned, and required versions are kept.';
    const headers = document.querySelectorAll('.confirm-table th');
    headers[0].textContent = 'Name'; headers[1].textContent = 'Version'; headers[2].hidden = true;
    confirmColumns[0].style.width = '40%'; confirmColumns[1].style.width = '60%'; confirmColumns[2].hidden = true;
    $('confirm-list').innerHTML = plan.packages.map(p => `<tr><td>${p.removable ? `<label class="version-choice"><input type="checkbox" data-remove-version="${esc(p.version)}">${esc(p.name)}</label>` : `${esc(p.name)}<small class="dependency-note">${esc(p.reason)}</small>`}</td><td>${esc(p.version)}</td></tr>`).join('');
    $('start').textContent = 'Remove selected versions';
    $('start').disabled = true;
    $('confirm-list').onchange = () => { $('start').disabled = !$('confirm-list').querySelector('[data-remove-version]:checked'); };
    document.querySelector('.confirm-bottom > p').textContent = 'Only selected old versions are removed. Package caches and dependencies are kept.';
    document.querySelector('.confirm-scroll').scrollTop = 0;
    $('confirm-title').focus({preventScroll: true});
    return;
  }
  $('confirm-list').onchange = null;
  document.querySelector('.confirm-table th:first-child').textContent = 'Name';
  document.querySelector('.confirm-table th:nth-child(2)').textContent = 'Current';
  const cleanup = operationKind === 'cleanup';
  document.querySelector('.confirm-table th:nth-child(3)').textContent = cleanup ? 'Status' : 'New';
  if (cleanup) {
    $('confirm-title').textContent = plan.packages.length ? 'Remove remaining dependencies?' : 'No dependencies to remove';
    $('confirm-copy').textContent = (changed ? 'The plan changed. Review it before continuing. ' : '') + `${plan.rootName} is already uninstalled. ${plan.packages.length} unused ${plan.packages.length === 1 ? 'dependency is' : 'dependencies are'} ready to remove.`;
    $('confirm-list').innerHTML = [...plan.packages, ...(plan.kept || [])].map(p => `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(p.message || p.relationship || p.reason)}</small>${p.action === 'uninstall' ? confirmationNote(p.id) : ''}</td><td>${esc(p.version)}</td><td>${esc(p.status)}</td></tr>`).join('');
    $('start').textContent = plan.packages.length ? 'Remove dependencies' : 'Finish review';
    document.querySelector('.confirm-bottom > p').textContent = 'Shared, directly installed, pinned, and changed installations are kept.';
    document.querySelector('.confirm-scroll').scrollTop = 0;
    $('confirm-title').focus({ preventScroll: true });
    return;
  }
  $('confirm-title').textContent =
    operationKind === 'uninstall'
      ? `Uninstall ${plan.packages[0].name}?`
      : plan.selectedCount === 1 ? 'Update package?' : `Update ${plan.selectedCount} packages?`;
  $('confirm-copy').textContent =
    (changed ? 'The plan changed. Review it before continuing. ' : '') +
    (operationKind === 'uninstall' ? `Homebrew will uninstall this ${plan.packages[0].type === 'cask' ? 'Cask' : 'Formula'}${plan.packages.length > 1 ? ` and remove ${plan.packages.length - 1} unused ${plan.packages.length === 2 ? 'dependency' : 'dependencies'}` : ''}. ${plan.packages[0].type === 'formula' && plan.packages[0].installedVersions?.length > 1 ? 'All installed versions of this Formula will be removed. ' : ''}Shared and directly installed dependencies are kept.` : `${plan.selectedCount} selected · ${plan.packages.length - plan.selectedCount} additional changes.`) +
    (plan.excluded?.length ? ` Homebrew excluded: ${plan.excluded.join(', ')}.` : '');
  const notes = operationPackageNotes(plan.packages);
  $('confirm-list').innerHTML = plan.packages
    .map(
      (p) =>
        `<tr><td>${esc(p.name)}<small class="dependency-note">${esc(notes.get(p.id))}</small>${confirmationNote(p.id)}</td><td>${p.action === 'install' ? 'Not installed' : esc(p.version)}</td><td>${esc(p.availableVersion)}</td></tr>`
    )
    .join('');
  document.querySelector('.confirm-scroll').scrollTop = 0;
}
$('confirm').addEventListener('close', () => {
  if ($('confirm').open) return;
  $('confirm-list').replaceChildren();
  $('confirm-error').replaceChildren();
});
$('confirm').addEventListener('keydown', (event) => {
  if (updateMode !== 'confirming' || event.altKey || event.ctrlKey || event.metaKey) return;
  const list = document.querySelector('.confirm-scroll');
  const positions = {
    ArrowDown: list.scrollTop + 40,
    ArrowUp: list.scrollTop - 40,
    PageDown: list.scrollTop + list.clientHeight,
    PageUp: list.scrollTop - list.clientHeight,
    Home: 0,
    End: list.scrollHeight
  };
  if (!(event.key in positions)) return;
  event.preventDefault();
  list.scrollTop = positions[event.key];
});
function confirmDiscardCleanup(trigger) {
  if (!cleanupTaskID || updateBusy() || inventoryRefreshState !== 'idle') return;
  if (!popupScroll) popupReturnFocus = captureInventoryFocus(trigger);
  activeRequest = crypto.randomUUID();
  setUpdateMode('checking');
  postUpdate({action: 'prepareDiscardCleanup', recoveryID: cleanupTaskID, requestID: activeRequest});
}
