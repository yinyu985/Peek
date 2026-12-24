<h1 align="center">
  <img src="app/Resources/AppIcon-1024.png" width="76" alt=""><br>
  Peek
</h1>

<p align="center">
  <strong>Keep your favorite Mac windows at the edge of the screen.</strong><br>
  Hover to bring a window back. Move away to hide it. Or use a keyboard shortcut to do both.
</p>

<p align="center">
  <strong><a href="https://github.com/yinyu985/Peek/releases/latest">Download for macOS</a></strong> ·
  <a href="https://github.com/yinyu985/Peek/issues">Report an issue</a><br>
  <a href="README.md">简体中文</a> / <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/peek.webp" width="720" alt="Demo in Chinese. Notes slides in from the right on hover, then from the left with a shortcut">
</p>

## Check a source or jot down an idea without hunting for a window

When you’re writing, you might need a figure from a website or a place to save a thought. Give each window a spot so you can find it quickly and get back to your draft.

| App | Example |
| --- | --- |
| Safari | Hover on the right to check a source. Move back to your draft and Safari slips away. |
| Notes | Press a shortcut to bring Notes in from the left. Press it again when you’re done. |
| Reminders | Hover at the bottom to check off a task. Move away to tuck the list back under the screen. |

Choose hover, a shortcut, or both for each app. You can also bring a window forward from Peek’s menu. Hover and shortcuts keep working when you close settings.

Click **Pause** next to the trash icon to show the app’s windows on the current desktop and turn off its shortcut and hover controls. Click **Resume** to use your saved settings again. With hover and auto-hide enabled, a window under the pointer stays open. Otherwise it hides after the usual delay, without a mouse movement.

<p align="center">
  <a href="docs/images/applications.png"><img src="docs/images/applications.png" width="600" alt="Example settings for Safari, Notes, and Reminders"></a><br>
  <em>Example settings in Chinese. You start with an empty list and choose your own shortcuts.</em>
</p>

## Share an edge between windows

Keep chat at the top right and Calendar at the bottom right. Hover near the top of the right edge and only chat appears. Even if the two windows overlap, a single hover brings up just one.

If you have a second display on the right, try keeping chat on the left edge of your main display. If the Dock is there too, Peek leaves the section along its icons free, even when the Dock is hidden. Hover over the window strip above or below the Dock to bring chat back.

## Make the windows feel right

- **Keep your preferred size.** Widen Calendar and it stays that wide next time. Dragging it to the middle of the screen leaves your chosen edge in place.
- **Set the timing.** Set separate show and hide durations. At zero seconds, Peek tries to snap windows into place on the left, right, and bottom edges. It may briefly disable the target app’s enhanced accessibility mode while writing a position, then immediately try to restore it. Peek skips this step when VoiceOver or Switch Control is on. Some apps may still animate.
- **Switch desktops.** Peek can take you to the desktop that holds your window. Turn this off if you prefer to stay on your current desktop.

## Bring a window back from the top

The left, right, and bottom edges leave a thin strip of the window visible. You choose how much. The **top edge** can hide the window completely. Hover over its spot at the top or press a shortcut to bring it back.

This experimental option is off by default. You can minimize a single window or hide all windows of the app together.

<p align="center">
  <a href="docs/images/behavior.png"><img src="docs/images/behavior.png" width="48%" alt="Default visible strip, hover delay, and animation durations"></a>
  <a href="docs/images/general.png"><img src="docs/images/general.png" width="48%" alt="General settings with the experimental top edge enabled"></a><br>
  <em>Default timing on the left and an example with the top edge enabled on the right. Shown in Chinese.</em>
</p>

## Installation

Requires an **Apple silicon Mac running macOS 13 or later**.

1. Download `Peek-VERSION-arm64-self-signed.dmg` from the [latest release](https://github.com/yinyu985/Peek/releases/latest).
2. Open the DMG, drag `Peek.app` into **Applications**, and open it from there.
3. When prompted, enable Peek in **System Settings → Privacy & Security → Accessibility** so it can move and focus windows. In Peek’s **General** tab, click **Grant Access** or **View** to return to that setting.

This self-signed build hasn’t been notarized by Apple. If macOS blocks it, verify that the download came from the project’s release page. If you trust the file, go to **System Settings → Privacy & Security**, find Peek, and click **Open Anyway**.
