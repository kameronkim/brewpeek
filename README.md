<h1><img src="BrewPeek/Resources/AppIcon.png" alt="" width="64" height="64" align="absmiddle"> BrewPeek</h1>

**Your installed Homebrew packages, at a glance.**

BrewPeek is a macOS app for viewing and managing your Homebrew packages in one place.

[한국어 설명서](README.ko.md)

![BrewPeek installation overview and package list](docs/images/brewpeek-overview.png)

## Getting started

Requires an Apple Silicon Mac with Homebrew installed. Download BrewPeek from [GitHub Releases](https://github.com/kameronkim/brewpeek/releases), extract the archive, and open `BrewPeek.app`.

App menus and native dialogs support English and Korean. The package list is in English.

## Package views

The overview shows how many packages are installed, the breakdown by formula and cask, and how much space the Cellar uses.

| View | Shows |
|---|---|
| Updates | Packages with available updates |
| Library | Installed packages |
| Notes | Installed packages with notes |

## Search and filters

Search by package name, description, category, tap, or note text.

In **Library**, choose which installations to show.

| Scope | Shows |
|---|---|
| Direct | Formulae and casks recorded as explicitly requested |
| All | All installed packages |
| Leaf | Formulae marked as leaves by Homebrew |
| Dependency | Formulae not marked as leaves |

## Inspecting a package

| Display | Meaning |
|---|---|
| Installed | The currently installed version |
| Available | The version available for update |
| DEPRECATED | A package that Homebrew has deprecated |
| SECURITY REVIEW | A formula with open vulnerability findings reported by Homebrew |

Click a package row to open its details.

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

Notes you write with **Add note** in package details appear below the package name in the list. Use **Manage notes** to manage all your notes.

## Updating packages

| Action | How to use it |
|---|---|
| Update one package | Click **Update** beside the package. |
| Update selected packages | In **Updates**, click **Select**, choose packages, then click **Update**. |
| Update all packages | Click **Update all** to review all available updates, regardless of your search or filters. |
| Queue packages | While an update is running, click **Queue** beside another package. |

**Reviewing changes**

Review the current and new versions and any dependency changes, then click **Update** to begin.

**Update queue**

Click **Queued ×** to remove a package from the queue. When the current operation finishes, click **Review** to check the remaining packages and start the next update.

**Running apps**

Click **Quit app**, then **Retry** once the app closes. Click **Reopen** after the update to open the app again.

**Quitting after an update**

When no other updates are queued, choose **Quit when finished** to quit automatically. You can have BrewPeek reopen any apps it closed before it quits.

If an update or uninstall requires administrator permission, BrewPeek asks for your macOS account password. It does not save the password.

## Menu bar and automatic checks

Choose **Keep in Menu Bar** from the **BrewPeek** app menu to check for package updates every six hours, even with the window closed. Quitting BrewPeek stops background checks.

| Menu item | Action |
|---|---|
| Open BrewPeek | Open the package list |
| Check for Package Updates | Check for updates now |
| Keep in Menu Bar | Keep BrewPeek in the menu bar when you close the window |
| Launch at Login | Start BrewPeek at login (macOS 13 or later) |

## Removing packages and old versions

Open a package's details and click **Uninstall** to remove a cask or directly installed formula. Review the package and any unused dependencies before confirming. Shared and directly installed dependencies are kept.

For a formula with multiple installed versions, choose **Manage versions** to select old versions for removal. Homebrew determines which versions can be removed; versions still in use or required by other packages are kept. This action does not remove package caches or dependencies.

## Checking your environment

Click **Environment** at the top right to see your Homebrew version and installation path, Mac architecture, macOS version, Cellar and Caskroom disk usage, and additional taps.

## Refreshing

Click **Refresh** to check installed packages and available updates.

## Removing BrewPeek

Choose **Remove BrewPeek…** from the **BrewPeek** menu and confirm to move the app and its saved data to the Trash and disable launch at login. Your Homebrew packages remain installed.
