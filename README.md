<div align="center" markdown="1">

[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Last Commit](https://img.shields.io/gitea/last-commit/pr-fuzzylogic/mac_software_updater?gitea_url=https%3A%2F%2Fcodeberg.org&label=last%20update&color=blue)](https://codeberg.org/pr-fuzzylogic/mac_software_updater/commits/branch/main)
[![Version](https://img.shields.io/badge/version-1.7.21-blue)](https://codeberg.org/pr-fuzzylogic/mac_software_updater/releases)

![Platform](https://img.shields.io/badge/macOS-12%2B-blue?logo=apple&logoColor=white)
![Zsh](https://img.shields.io/badge/shell-Zsh-blue?logo=gnu-bash&logoColor=white)
![Homebrew](https://img.shields.io/badge/needs-Homebrew-blue?logo=homebrew&logoColor=white)
![SwiftBar](https://img.shields.io/badge/GUI-SwiftBar-blue?logo=swift&logoColor=white)

![Sources](https://img.shields.io/badge/sources-GitHub_%26_Codeberg-blue?logo=git&logoColor=white)
![Maintenance](https://img.shields.io/badge/maintenance-automated-blue?logo=robot-framework&logoColor=white)

</div>


# macOS Software Update & Migration Toolkit 

Mac Software Updater is a targeted automation tool designed to bring order to your macOS environment. This project combines **Homebrew**, **Mac App Store CLI (mas)**, and **SwiftBar** to solve two specific problems:
1.  **Migration:** Moving manually installed applications under the control of package managers (App Store or Homebrew).
2.  **Updates:** Monitors updates from the menu bar and applies them via a single terminal command.

> **⚠️ Note to Contributors & Testers**
>
> * **Pull Requests:** Please submit all changes to the **`develop`** branch. The `main` branch is reserved for stable releases.
> * **Upcoming Features:** Want to try the latest version before it's released? Switch to the `develop` branch to see what's next.

## 🚀 Key Features

* **Fail-Safe Migration:** Safely converts "Drag & Drop" apps to Homebrew Casks or App Store versions without data loss.
* **Menu Bar Dashboard:** Detailed breakdown of Casks, Formulae, Store apps, and Developer Tools (with version numbers).
* **One-Click Update:** Runs `brew upgrade`, `mas upgrade`, and global dev tools updates in a terminal window with a single click.
* **Built-in Uninstaller:** A dedicated script to safely remove the toolkit and its logs.
* **Smart History:** Tracks how many updates you've installed over the last 7 and 30 days.
* **Apple Silicon Ready:** Works natively on Apple Silicon and Intel Macs.
* **Resilient Updates:** Features a smart failover system that automatically switches to a backup server (Codeberg) if GitHub is unreachable.
* **Granular Control:** Easily ignore (pin) specific updates directly from the menu if you need to stay on an older version.
* **Modular Updates:** Optional App Store and Developer Tools (`npm`, `pipx`, `cargo`) support. Enable or disable these modules globally if you prefer to manage them manually.
* **Vulnerability Auditing:** Alerts on high-severity security vulnerabilities in Homebrew packages (powered by `brew vulns`), linking directly to OSV databases with an option to run interactive terminal scans.
* **macOS System Updates:** Detects pending system software updates (macOS, Safari) and provides one-click access to macOS System Settings.
* **Configurable Refresh Scope:** Control whether menu actions trigger a single plugin reload or a global SwiftBar refresh.
* **Unmonitored Apps Tracking:** Lists applications not managed by Homebrew or the App Store, with options to reveal them in Finder or hide them from the list.

## ⚙️ How It Works

This is not a generic maintenance utility. It is a set of two scripts performing specific tasks:

### 1. Migration Wizard (`setup_mac.sh`)
Run via terminal, this script scans your `/Applications` folder to detect unmanaged software. For every app found, it checks if a matching version exists in Homebrew or the App Store.

* **Installation:** It can reuse your Homebrew and other tools, but if you don't have them, they will be installed
* **Verification:** Distinguishes between System apps, Homebrew apps, and manually downloaded apps. It will only migrate unmanaged versions
* **The Decision:** For every "unmanaged" app (e.g., Spotify or Chrome installed manually), it asks you for an action (depending on availability):
    * **[A]pp Store:** Replaces the manual version with the official App Store version.
    * **[B]rew Cask:** Replaces the manual version with a Homebrew Cask (preserving settings).
    * **[L]eave:** Keeps the app exactly as it is.
* **🛡️Safety First:** Before any migration, it creates a local backup (`.app.bak`). If the new installation fails (network error, hash mismatch) it automatically restores the original application. Only removes the backup if the installation was 100% successful.



### 2. Menu Bar Monitor (`update_system.x.sh`)
A lightweight plugin for **SwiftBar**.
* **Status:** A discreet icon in the menu bar displays the total count of available updates (combining Homebrew, App Store, Developer Tools, and macOS updates), confirms that everything is up to date, or alerts about detected vulnerabilities.
* **Action:** Clicking "Update Everything" launches a terminal window to run `brew upgrade`, `mas upgrade`, and global dev tools updates (`npm`, `pipx`, `cargo`), followed by a system cleanup and notification about pending macOS system updates.


## 📸 Screenshots

<table width="100%">
  <tr>
    <td width="50%" align="center"><b>Main Menu Status</b><br>Overview of Homebrew and App Store updates</td>
    <td width="50%" align="center"><b>History</b><br>Submenu tracking update counts for the last 7 and 30 days</td>
  </tr>
  <tr>
    <td valign="top" align="center">
      <img src="img/menubar_monitor.png" alt="Main View" height="400">
    </td>
    <td valign="top" align="center">
      <img src="img/menubar_monitor_history.png" alt="History" height="400">
    </td>
  </tr>
  <tr>
    <td width="50%" align="center"><b>Monitored apps</b><br>Submenu showing numbers of monitored apps</td>
    <td width="50%" align="center"><b>Managed Apps List</b><br>Submenu showing details of monitored apps</td>
  </tr>
  <tr>
    <td valign="top" align="center">
      <img src="img/menubar_monitor_details.png" alt="Formulae Details" width="100%">
    </td>
    <td valign="top" align="center">
      <img src="img/menubar_monitor_managed_apps.png" alt="Managed Apps List" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" align="center"><b>Preferences</b><br>Change Update Frequency, disable or force</td>
    <td width="50%" align="center"><b>Migration tool</b><br>CLI Tool</td>
  </tr>
  <tr>
    <td valign="top" align="center">
      <img src="img/menubar_preferences.png" alt="Main View" width="100%">
    </td>
    <td valign="top" align="center">
      <img src="img/migration_utility.png" alt="History" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" align="center"><b>macOS Updates</b><br>Pending macOS and system component updates</td>
    <td width="50%" align="center"><b>Security Auditing</b><br>High-severity Homebrew vulnerabilities detection</td>
  </tr>
  <tr>
    <td valign="top" align="center">
      <img src="img/macos_updates.png" alt="macOS Updates" width="100%">
    </td>
    <td valign="top" align="center">
      <img src="img/vulnerabilities.png" alt="Vulnerabilities View" width="100%">
    </td>
  </tr>
</table>



### Menu Bar States

| Status | Icon Appearance | Description |
| :--- | :--- | :--- |
| **Up to Date** | <img src="img/menubar_icon_everything_updated.png?v=2" height="24" alt="Everything Updated"> | System is clean, checkmark icon displayed. |
| **Updates Ready** | <img src="img/menubar_icon_update_ready.png?v=2" height="24" alt="Updates Ready"> | Badge with update count and red sync icon. |
| **Plugin Update** | <img src="img/menubar_icon_plugin_update.png" height="24" alt="Plugin Update"> | New version of the toolkit is available. |
| **High Vulnerabilities Found** | <img src="img/menubar_icon_vulns.png" height="24" alt="Vulnerabilities"> | Shield icon alert displayed when applications are up to date, but high-severity security vulnerabilities are detected in Homebrew packages. |


### Preferences & Control
Manage the plugin behavior directly from the menu.

| Feature | Description |
| :--- | :--- |
| **Update Frequency** | Toggle check intervals: `1h`, `2h`, `6h`, `12h`, or `1d`. |
| **Terminal App** | Choose preferred terminal: `Terminal`, `iTerm2`, `Warp`, `Alacritty`, or `Ghostty`. |
| **Self-Update** | Check for updates. The plugin will scan GitHub and Codeberg for its own new versions. |
| **Update Channel** | Switch between `Stable (Main)` and `Beta (Develop)` releases instantly. |
| **App Store** | Toggle `mas` integration on/off directly from the menu. |
| **Dev Tools** | Toggle `npm`, `pipx`*, and `cargo` integration on/off directly from the menu. |
| **macOS Updates** | Toggle checking for pending macOS system and security updates on/off. |
| **Global Refresh** | Toggle whether refresh actions reload all SwiftBar plugins or only this monitor (Because of SwiftBar bug). |
| **Autostart** | Toggle SwiftBar automatic startup in macOS Login Items. |
| **Rescan & Migrate Apps** | Re-runs the migration wizard to scan `/Applications` and update the unmonitored apps list. |
| **Manage Skipped Apps** | View, reveal in Finder, or unskip applications hidden from the Unmonitored Apps section. |
| **Manage Ignored Apps** | View and restore pinned Homebrew formulae or ignored Cask, App Store, and Dev Tools items. |

<sub>* Requires pipx 1.16.0+ for tracking. Older versions will show a Config Warning.</sub>


## 🛠 Quick Start

### 1. Run the Installer
The fastest way to start is to run this command in your Terminal. It downloads and triggers the migration wizard:

**Option A: Standard Install (GitHub)**
```bash
curl -L https://github.com/pr-fuzzylogic/mac_software_updater/releases/download/v1.7.21/Installer.zip -o Installer.zip && unzip -q Installer.zip && cd mac_software_updater && chmod +x setup_mac.sh && ./setup_mac.sh
```

**Option B: Emergency Mirror (Codeberg)**
```bash
zsh -c "$(curl -fsSL https://codeberg.org/pr-fuzzylogic/mac_software_updater/raw/branch/main/setup_mac.sh)"
```

### 2. Follow the Wizard
The script will prompt you on how to handle detected applications. You can choose to migrate them or skip the process entirely.

### 3. Finish
Once completed, **SwiftBar** will launch automatically with the update monitor loaded.

> **Important:** If macOS asks for permission to access your Documents folder, click **Allow**. This is required for SwiftBar to write and read the plugin file.

### Optional: Enable Touch ID for sudo
Optional terminal configuration to authenticate sudo using fingerprint:

```bash
# Enable Touch ID for terminal sudo on macOS
sudo /usr/bin/install -o root -g wheel -m 0444 /etc/pam.d/sudo_local.template /etc/pam.d/sudo_local
sudo /usr/bin/sed -i '' 's/^#auth\(.*pam_tid\.so\)$/auth\1/' /etc/pam.d/sudo_local

# verify
/usr/bin/grep pam_tid /etc/pam.d/sudo_local

# check
sudo true
```

---

## 📦 Tools Used

This toolkit acts as the "glue" integrating standard macOS power-user tools:

* **[Homebrew](https://brew.sh)** – The primary package manager. Used to install and update the majority of applications. Features security auditing via `brew vulns` (requires Homebrew 6.0.11 or newer).
* **[mas-cli](https://github.com/mas-cli/mas)** – Command-line interface for the Mac App Store. Allows updating Store apps without opening the GUI.
* **[SwiftBar](https://swiftbar.app)** – Open-source app that runs the monitor script and displays the output in the macOS menu bar.
* **[npm](https://www.npmjs.com)**, **[pipx](https://pipx.pypa.io)** *(1.16.0+ required)*, **[cargo-update](https://github.com/nabijaczleweli/cargo-update)** – Optional, only needed if you enable **Dev Tools** tracking in Preferences. pipx versions older than 1.16.0 lack native `--outdated --output=json` support and will be flagged with a Config Warning in the menu.

---

## 🗑️ Uninstallation

If you decide to remove the toolkit, an uninstaller script is automatically placed in your application support folder during setup.

To uninstall:
1. Open **Terminal**.
2. Run the following command:

```zsh
~/Library/Application\ Support/MacSoftwareUpdater/uninstall.sh
```

---

## 📝 Notes
> **Limitation:** Apple-native apps (e.g., iMovie) are often invisible to the mas CLI. While this plugin provides a workaround to monitor these "Ghost Apps," the actual update must be performed manually in the App Store.
>
> **Known Issue:** Apps running as iPad/iPhone wrappers on Apple Silicon are invisible to this tool. This is a limitation of the upstream `mas` command-line utility used for App Store interactions.
>
> **Important:** Plugin updates are detected by comparing the `<bitbar.version>` header against the remote script. Local cosmetic edits with the same version number do not trigger an update alert, and updates are only installed when you trigger them manually.

## License

MIT License.
