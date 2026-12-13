<p align="center">
  <img src="app/Resources/AppIcon-1024.png" width="96" alt="Peek icon">
</p>
<h1 align="center">Peek</h1>
<p align="center"><a href="README.md">简体中文</a> · <a href="README.en.md">English</a></p>
<p align="center">Hide windows you are not using. Bring them back when you need them.</p>
<p align="center"><a href="https://the-peek.pages.dev">Website</a> · <a href="https://github.com/yinyu985/Peek/releases/latest">Download</a></p>

Peek is a lightweight window utility for macOS. Choose a hide position for each app and control its window with a shortcut, edge hover, or both.

- **Chinese and English**: choose 简体中文 or English in General → Language. Pages, menus, and messages update immediately.
- **A shortcut for each app**: give each application its own shortcut and hide position.
- **Two ways to trigger**: choose **Hover only**, **Keys only**, or **Both** for each app. Hover only needs no shortcut; switch the trigger in the app row.
- **Auto show and hide**: hover over the window's segment of the screen edge to show it. Move away to hide it after the hide delay. Windows sharing an edge do not all appear at once.
- **Keep a visible strip**: choose 0–100 logical pixels for the left, right, and bottom edges. The default is 10.
- **Keep window sizes**: Peek keeps the current window size. Dragging a window does not change its assigned edge.
- **Set your own timing**: adjust delays and movement durations, or turn off automatic behavior and use shortcuts alone.
- **Top edge (experimental)**: minimize one window or hide the entire application, then hover over its top edge segment to restore it.
- **Optional desktop switching**: recalling a window can switch to its desktop by default. Turn this off to act only on the current desktop.

## Interface

Add applications, choose hide positions and triggers, and record shortcuts:

<img src="docs/images/applications.png" width="600" alt="Peek Apps page: application list, hide positions, triggers, and shortcuts">

Set automatic behavior, visible strip width, delays, and animation durations:

<img src="docs/images/behavior.png" width="600" alt="Peek Behavior page: automatic behavior, visible strip, and timing settings">

In General, choose a language and appearance, set launch behavior and menu bar visibility, and manage top edge hiding and desktop switching. By default, top edge hiding is off and desktop switching is on.

<img src="docs/images/general.png" width="600" alt="Peek General settings for language, appearance, launch at login, menu bar icon, top edge hiding, and desktop switching">

*These screenshots show the Chinese interface in light mode with example settings and top edge hiding enabled. Choose English in General → Language to use the English interface.*

## Installation

Requires **macOS 13 or later**. Supports Apple Silicon and Intel.

1. Open **[Download the latest release](https://github.com/yinyu985/Peek/releases/latest)** and choose the installer for your Mac. You do not need the Source code downloads:
   - **Apple Silicon (M series)**: `Peek-version-arm64.dmg`
   - **Intel**: `Peek-version-x86_64.dmg`
   - To check your chip, open the Apple menu → About This Mac.
2. Open the DMG and drag **Peek** into the **Applications** folder beside it.
3. Open Peek from Applications. If macOS blocks it, follow the steps below.

Peek checks GitHub for updates daily by default. In **About**, you can turn off **Automatically check for updates** or click **Check for Updates** at any time.

A green dot next to **About** means an update is available. Click **Download Update** to get the DMG for your Mac. Quit the old version, drag in the new version, and choose Replace.

### First launch: macOS security prompt

Peek **has not been notarized by Apple**, so macOS may block its first launch. If you trust the download:

1. Try to open Peek, then dismiss the warning.
2. Open **System Settings → Privacy & Security** and scroll to Security.
3. Select **Open Anyway** for Peek, then authenticate and confirm as prompted.

Button names may vary between macOS versions. See [Apple's instructions](https://support.apple.com/guide/mac-help/mh40616/mac).

If a download quarantine flag still prevents launch, and you trust this copy, you can remove the flag from **Peek** alone:

```sh
xattr -dr com.apple.quarantine "/Applications/Peek.app"
open "/Applications/Peek.app"
```

If Peek is installed in your home folder, use `"$HOME/Applications/Peek.app"` instead. These commands affect only Peek; they do not disable system-wide security checks.

### Grant Accessibility access

Follow Peek's prompt to **System Settings → Privacy & Security → Accessibility** and enable Peek. This permission lets Peek move and focus the application windows you add.

## Getting started

1. Open Apps and select Add app. To set up the initial edge trigger, the target application must be running with a standard window open.
2. Choose a hide position. **Start with Left or Right**; the top edge is an optional experiment.
3. Choose a trigger next to the direction. New apps use **Hover only** by default, with no shortcut. Hover over the matching edge to show the window and move away to hide it. **Keys only** and **Both** need a shortcut. Press it to show the window, then press it again while the window is in front to hide it. Switching back to **Hover only** clears the shortcut. Turning off **Auto show and hide** in Behavior pauses all hover triggers.
4. In Behavior, adjust Visible strip and the four timing settings. The strip is measured in macOS logical pixels (pt) and applies on the next hide. Zero keeps a minimal 1pt edge to reduce the chance of macOS pulling the window back. Both delays and both animation durations default to zero seconds. Increase the show and hide durations to animate the window.

### Top edge (experimental)

Enable **Top edge (experimental)** in General to make Top available in application direction menus. Choose one of two modes:

- **Minimize window (default)**: minimize only the bound window.
- **Hide application**: hide all windows of that application together. Restoring brings the bound window forward and preserves its position and size.

**Use Minimize window for applications with multiple windows, such as browsers or Finder.** Set the top hide method in General for all apps. The information icon beside it explains the scope. In Apps, choose only the direction: top, bottom, left, or right.

With Hide application, moving the pointer into another visible window, image viewer, or panel owned by the same application process keeps the app visible. Automatic hiding starts after leaving those windows and the top-edge corridor. Left, right, and bottom hiding still affect only the bound window.

Hover over the screen's top edge segment corresponding to the original window width, or press its shortcut to restore it. Leaving the window and the path from the top edge hides it after the hide delay. Moving through the menu bar into the window keeps it open. No separate title bar is needed. Peek remembers each application’s successful recall method and uses it directly next time, including after a restart. WeChat uses the system reopen request directly. Show and hide delays apply to both modes; macOS controls the transitions, so Peek's show and hide durations do not apply. Changing modes restores an already hidden window using its previous mode, then uses the new mode on the next hide.

Turning it off removes Top from direction menus. Existing top bindings show Disabled and can be changed to another direction. Hovering at the top can still restore windows hidden by Peek. It won’t launch an app or reopen a closed window. If you minimize a window yourself, you can bring it back with its shortcut, by choosing the app in the Peek menu, or by hovering over its enabled edge segment. If you hide the entire app yourself, show it from the Dock first. Click the exclamation mark beside the switch for details.

A red border marks each app with an issue. Click the icon, name, or empty space inside the border to see the reason at the bottom of the panel. Click the message to read it in full.

Bindings, shortcuts, and saved edge segments remain after the target app quits. Under **General → When an app isn’t running**, choose **Launch with shortcut**, **Launch on hover**, or **Do nothing** (the default). This applies to all bindings. Shortcut launch uses the app’s assigned shortcut. Hover launch requires automatic behavior, a binding that allows hover, and a saved edge segment. Apps that are already running use their usual triggers.

When WeChat is tucked against the left, right, or bottom edge, click its menu bar icon to bring the window back.

You can resize the main window at any time. Peek remembers its size when you release the mouse and hides it when the pointer leaves. After an app restarts, Peek recognizes its main window and keeps its current size. A fixed-size login window with a different size stays visible while Peek waits. If automatic hiding has not resumed, click the window you want to hide and press its assigned shortcut once.

Peek reserves a 16×16pt area at each screen corner for system Hot Corners. You can still reveal a window when the Dock slides out on the same edge. Peek pauses automatic actions when it detects Launchpad or Mission Control.

### Recommended: assign the target app to All Desktops

Right-click the application in the Dock and choose **Options → Assign To → All Desktops**. This usually lets you use Peek across desktops without switching first. If Assign To is missing, create another desktop in Mission Control.

This is optional. **Allow desktop switching** in General controls how windows on other desktops are recalled:

- **Off**: act only on the current desktop. Hover and shortcuts do not request a switch to another desktop.
- **On (default)**: activating the target window may ask macOS to switch to its desktop. For example, if you are on desktop 1 and the window is on desktop 2, Peek attempts to switch to desktop 2, rather than moving the window to desktop 1.

Click the **exclamation mark** beside the switch for details. Switching depends on macOS window and Mission Control behavior. If the switch does not complete, Peek stops and explains the issue without changing system settings.

### Language, appearance, and general settings

Choose **简体中文** or **English** in General → Language. Pages, menus, help, and error messages update immediately, without restarting. On first launch, Peek uses Simplified Chinese if your preferred system language is Chinese. Otherwise it uses English. Peek remembers any language you choose manually.

General → Appearance defaults to **System**, which follows macOS. Choose **Light** or **Dark** to set a fixed appearance for Peek. Changes apply immediately and persist across restarts.

New configurations have top edge hiding off and desktop switching on. Updates preserve your existing switch choices.

Click the Peek icon in the menu bar, then choose an app to bring its window to the front. Choosing it again keeps the window open. Each row shows the assigned shortcut or “Hover only”. You can click either kind of row to launch an app, even when **When an app isn’t running** is set to **Do nothing**.

General also contains launch at login and menu bar visibility. Press **⌘W**, click the close button, or hide Peek to close its settings window and remove its running Dock icon. Shortcuts and automatic behavior keep working; you do not need to quit. Choose Open Peek from the menu bar or reopen Peek.app in Finder to restore settings and the Dock icon. Peek does not change icons you have pinned to the Dock.

**Troubleshooting:** Peek logs window requests, wait times, outcomes, and failure reasons locally in `~/Library/Logs/Peek/`. It keeps the latest seven UTC dates. When reporting an issue, share the entries around the time it occurred. Logs include application identifiers and window geometry, but not window titles or typed text. Review them before sharing.

**Compatibility:** Desktop switching has been checked between ordinary desktops on a single display. Recall is not guaranteed for every application, full-screen Space, multiple displays, or Stage Manager. Exit full screen before using Peek. Some apps keep part of the title bar visible at the bottom. To show less of the window, try the left or right edge.
