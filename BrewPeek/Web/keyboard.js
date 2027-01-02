function ignoreKey(event) {
  return event.defaultPrevented || event.isComposing || event.keyCode === 229;
}

// Editors and menus handle their own keys first. An open dialog owns the remaining shortcuts.
document.addEventListener('keydown', event => {
  if (ignoreKey(event) || event.altKey) return;
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f') {
    event.preventDefault();
    window.focusPackageSearch();
    return;
  }
  if (event.ctrlKey) return;
  if (document.querySelector('dialog[open]')) return navigateDialog(event);

  if (event.metaKey && event.shiftKey && !appInstallButton.hidden &&
      (event.code === 'KeyU' || event.key.toLowerCase() === 'u')) {
    event.preventDefault();
    if (!event.repeat && !appInstallButton.disabled) appInstallButton.click();
    return;
  }
  if (!scopeMenu.hidden) {
    event.preventDefault();
    navigateScopeMenu(event);
    return;
  }
  if (brewData) navigatePackages(event);
});
