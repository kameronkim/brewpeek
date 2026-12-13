<h1><img src="BrewPeek/Resources/AppIcon.png" alt="" width="64" height="64" align="absmiddle"> BrewPeek</h1>

**Your installed Homebrew packages, at a glance.**

BrewPeek is a macOS app for viewing and managing your installed Homebrew packages. Explore your package list, dependencies, and disk usage in one window, then update packages, uninstall them, or remove old versions.

[한국어 설명서](README.ko.md)

![BrewPeek installation overview and package list](docs/images/brewpeek-overview.png)

## Getting started

Requires an Apple Silicon Mac with Homebrew installed. Download BrewPeek from [GitHub Releases](https://github.com/kameronkim/brewpeek/releases), extract the archive, and open `BrewPeek.app`. On first launch, the package list appears after BrewPeek collects your installation information.

The current version appears beside **BREWPEEK** at the top left. BrewPeek checks for updates on every launch. Click a version number to view its release notes.

When a new version is available, click **Update** to install it. BrewPeek relaunches and restores your previous view.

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
| Formula | Formulae only |
| Cask | Casks only |

Use the menu beside **All categories** to choose which installations to show.

| Scope | Shows |
|---|---|
| All | Every installation in the current tab, including those with no install-origin record |
| Direct | Formulae and casks recorded as explicitly requested |
| Leaf | Formulae marked as leaves by Homebrew |
| Dependency | Formulae not marked as leaves |

The **Updates** tab appears when updates are available. When Homebrew reports open vulnerability findings, select **Security review** below the overview to see the affected formulae.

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
| Security · Homebrew | Reported version, linked vulnerability IDs, and severity for open findings. |

Click a path under **Installed path** or **Actual app** to reveal the folder or app in Finder.

## Package notes

In package details, click **Add note** to record why you use a package. The note appears below its name in the list, and you can find the package by searching for the note text.

Click **Edit note** to change it, or clear the text and save to delete it. Press `Enter` to save or `Esc` to cancel editing.

## Updating packages

Click **Update** beside a package version, or **Update all** to update all available packages. Update all appears to the left of Refresh whenever updates are available, even if you are viewing a different filter.

BrewPeek asks Homebrew to check the changes first. The confirmation table shows each package's **Current** and **New** versions, including related dependencies. Where the relationship is known, **Required by** or **Uses** explains why a related package is included. New dependencies are marked **Not installed**. Review the list and click **Update** to begin.

Homebrew manages the downloads and installation order. Keep BrewPeek open until the operation finishes.

If an app is running, choose **Quit app**, then **Retry** after it closes. Once its update succeeds, open **View results** and choose **Reopen** beside that app.

During an update, close the window or press ⌘Q and choose **Quit when finished**. BrewPeek quits once all updates succeed and the inventory is saved. You can have it reopen any apps it closed before it quits. **Cancel** in the progress panel cancels the scheduled quit only. The package update continues.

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

## Removing BrewPeek

Open the **BrewPeek** app menu and choose **Remove BrewPeek…**. Confirm with **Move to Trash** to move the app and its saved data to Trash. Your Homebrew packages remain installed.
