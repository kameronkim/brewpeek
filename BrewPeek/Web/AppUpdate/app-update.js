let installingAppUpdate = false;
let nativeAppInstallEnabled = false;
const appInstallButton = $('app-update-install');
appInstallButton.addEventListener('click', () => {
  if (!appInstallButton.hidden && !appInstallButton.disabled) postUpdate({action: 'installAppUpdate', offerID: appInstallButton.dataset.offerId});
});

function syncAppInstallAvailability() {
  appInstallButton.disabled = !canInstallAppUpdate();
}
function setReleaseLink(link, version, current) {
  link.textContent = version ? version + (current ? '' : ' available') : '';
  if (version && /^[0-9]+[.][0-9]+[.][0-9]+$/.test(version)) {
    link.href = 'https://github.com/kameronkim/brewpeek/releases/tag/v' + version;
    link.setAttribute('aria-label', 'View ' + (current ? 'current' : 'available') + ' BrewPeek ' + version + ' release notes');
  } else {
    link.removeAttribute('href');
    link.removeAttribute('aria-label');
  }
}
window.setAppUpdateVersion = function (version, offerID, enabled, installing = false, currentVersion) {
  const current = $('app-current-version');
  current.hidden = !currentVersion;
  setReleaseLink(current, currentVersion, true);
  const label = $('app-update-version');
  setReleaseLink($('app-release-notes'), version, false);
  const downloadable = Boolean(version && offerID);
  label.hidden = !version || downloadable;
  const release = $('available-release');
  setReleaseLink(release, downloadable ? version : null, false);
  release.hidden = !release.hasAttribute('href');
  if (!release.hidden) release.textContent = `Release notes · ${version}`;
  appInstallButton.hidden = !downloadable;
  appInstallButton.dataset.offerId = offerID || '';
  nativeAppInstallEnabled = downloadable && enabled && !installing;
  syncAppInstallAvailability();
  appInstallButton.textContent = installing ? 'Updating…' : `Update ${version || ''}`.trim();
  if (downloadable && !installing) {
    const shortcut = document.createElement('kbd');
    shortcut.textContent = '⇧⌘U';
    appInstallButton.append(shortcut);
  }
  if (installingAppUpdate !== installing) {
    installingAppUpdate = installing;
    if (installing) backUpRelaunchDrafts();
    syncActionAvailability();
  }
};
