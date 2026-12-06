<h1><img src="BrewPeek/Resources/AppIcon.png" alt="" width="64" height="64" align="absmiddle"> BrewPeek</h1>

**Your installed Homebrew packages, at a glance.**

BrewPeek is a macOS app for viewing and managing your installed Homebrew packages. Explore your package list, dependencies, and disk usage in one window, then update packages, uninstall them, or remove old versions.

[한국어 설명서](README.ko.md)

![BrewPeek installation overview and package list](docs/images/brewpeek-overview.png)

## Getting started

Requires an Apple Silicon Mac with Homebrew installed. Download BrewPeek from [GitHub Releases](https://github.com/kameronkim/brewpeek/releases), extract the archive, and open `BrewPeek.app`. On first launch, the package list appears after BrewPeek collects your installation information.

1. Check the overview for a summary of your installation.
2. Search or filter the list to find a package.
3. Click a package row to expand its details.
4. After making changes outside BrewPeek, click **Refresh**.

The app menus, loading messages, and native dialogs use English or Korean according to your macOS language settings, including any language preference set specifically for BrewPeek. The package inventory page is in English.

## Reading the overview

The numbers at the top summarize your current installation.

| Label | Meaning |
|---|---|
| Installed | Total number of installed formulae and casks |
| Formulae | Command-line tools, libraries, and other formula packages |
| Casks | Apps, fonts, and other packages installed as casks |
| Leaves | Formulae reported as leaves by Homebrew, useful as a starting point for reviewing dependencies |
| Taps | Additional Homebrew package repositories |

Below the overview, you can also see the number of explicitly requested formulae and the disk space used by the Cellar, where Homebrew stores formula installations.

## Finding and filtering packages

Search by package name or description. Choose a category with **All categories**. The list opens on the **All** tab with **Direct** selected beside the category menu.

| Tab | Shows |
|---|---|
| All | Formulae and casks |
| Updates | Packages with an available update |
| Security review | Formulae with open vulnerability findings reported by Homebrew |
| Formula | Formulae only |
| Cask | Casks only |

Use the menu beside **All categories** to choose which installations to show.

| Scope | Shows |
|---|---|
| All | Every installation in the current tab, including those with no install-origin record |
| Direct | Formulae and casks recorded as explicitly requested |
| Leaf | Formulae marked as leaves by Homebrew |
| Dependency | Formulae not marked as leaves |

**Cask** offers All and Direct. If a search in Direct has matches in All, the suggested button switches scope and keeps your tab, search and category.

**Updates** and **Security review** appear when they have items. Both include dependencies and hide the scope menu. Your scope is restored when you return to browsing.

## Inspecting a package

The package list uses the following version information and labels.

| Display | Meaning |
|---|---|
| Version | The installed version |
| Available | The new version when Homebrew reports an available update |
| DEPRECATED | A package that Homebrew has deprecated |
| SECURITY REVIEW | A formula with open vulnerability findings reported by Homebrew |

Click a package row to expand the following details. Click it again to collapse them.

| Field | Description |
|---|---|
| Category / Install origin | The package category and whether a package was explicitly requested |
| Homepage / Source tap | The project's website and the repository that provides the package |
| Dependencies | Packages required by the installed package |
| Used by · Installed formulae | Installed formulae that depend on this package, with any personal note shown below the corresponding name |
| Disk usage / Installed path | The size and location of the Homebrew installation |
| Actual app | For casks with an app bundle, the detected app's version, location, and size |
| Security · Homebrew | The reported version, vulnerability IDs, severity, descriptions, and reported fixes. Findings resolved by Formula patches are listed separately. |

For casks, the Homebrew installation and the actual app bundle are shown separately, so you can inspect both the Caskroom record and the app itself.

Use **Add note** in package details to jot down why you use a package. The list shows the note below the package name, and you can search for its text. Expand the package to see the full note and original description. Use **Edit note** to change it, or save an empty note to remove it. Update and uninstall confirmations show saved notes below each affected package, including dependencies. Notes stay on this Mac when the inventory refreshes or a package is removed and reinstalled.

Open **Report → Package Notes…** to search all saved notes by package name or note text. Removed packages are marked **Not installed**. Use **Delete note** to remove an individual note.

When Homebrew confirms a rename within the same tap, package details also show notes saved under the former name. In **Package Notes**, you can find these notes by either name. You can also search their text and keep a separate note under the current name.

## Updating packages

Click **Update** beside a package version, or **Update all** to update all available packages. Update all appears next to Refresh whenever updates are available, even if you are viewing a different filter.

BrewPeek asks Homebrew to check the changes first. The confirmation table shows each package's **Current** and **New** versions, including related dependencies. Where the relationship is known, **Required by** or **Uses** explains why a related package is included. New dependencies are marked **Not installed**. Review the list and click **Update** to begin.

Homebrew manages the downloads and installation order. Keep BrewPeek open until the operation finishes.

If an app is running, choose **Quit app**, then **Retry** after it closes. Once its update succeeds, open **View results** and choose **Reopen** beside that app.

To leave during an update, close the window or press ⌘Q and choose **Quit when finished**. BrewPeek quits after all updates succeed and the inventory is saved. If BrewPeek closed any apps for the update, you can have it reopen them first. This option starts checked and remembers your choice on this Mac. **Cancel** in the progress panel keeps BrewPeek open while the update continues.

If Homebrew requires administrator permission during an update or uninstall, BrewPeek asks for your macOS account password in a secure input window. The password is not saved.

## Removing packages and old versions

Open a package's details and click **Uninstall** to remove a cask or directly installed formula. Review the package and any unused dependencies before confirming. Shared and directly installed dependencies are kept.

For a formula with multiple installed versions, choose **Manage versions** to select old versions for removal. Homebrew determines which versions can be removed; versions still in use or required by other packages are kept. This action does not remove package caches or dependencies.

## Checking your environment

The **Environment** section shows your Homebrew installation prefix and version, Mac architecture, macOS version, and the disk usage of the Cellar and Caskroom. **Additional taps** lists the extra package repositories registered with Homebrew.

## Refreshing and saved data

BrewPeek shows the saved inventory when it opens, then checks current installation information and available updates using Homebrew’s rules.

Use **Refresh** after making changes outside BrewPeek. The footer shows when the displayed information was last collected.

The latest inventory is saved locally at:

```text
~/Library/Application Support/BrewPeek/inventory.json
```

Each refresh replaces the saved inventory with the latest snapshot.

## Removing BrewPeek

Open the **BrewPeek** app menu and choose **Remove BrewPeek…**. Confirm with **Move to Trash** to move the app and its saved data to Trash. Your Homebrew packages remain installed.
