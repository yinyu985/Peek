<p align="center"><img src="app/Resources/AppIcon-1024.png" width="80" alt=""></p>

<h1 align="center">Peek</h1>

<p align="center">
  <strong>Keep Mac windows at the screen edge.</strong><br>
  Hover to show a window. Move away to hide it.<br>
  Or press a shortcut to show it and press again to hide it.
</p>

<p align="center">
  <strong><a href="https://github.com/yinyu985/Peek/releases/latest">Download&nbsp;for&nbsp;macOS</a></strong> ·
  <a href="#installation">Installation</a> ·
  <a href="#everyday-use">Everyday&nbsp;use</a> ·
  <a href="#customization">Customization</a> ·
  <a href="https://the-peek.pages.dev/">Website</a> ·
  <a href="https://github.com/yinyu985/Peek/issues">Feedback</a> ·
  <a href="#support">Support</a><br>
  <a href="README.md">简体中文</a> / <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="docs/images/peek-en.webp"><img src="docs/images/peek-en.webp" width="760" alt="Notes returns on hover, hides when the pointer moves away, then returns with a keyboard shortcut"></a><br>
  <em>Hover or press a shortcut to bring a window back.</em>
</p>

## Everyday use

**Try it with Notes.** Open a Notes window. In Peek, go to **Apps → Add app** and select Notes.

Move the pointer into Notes, then out again. By default, the window tucks away, leaving a narrow strip at the edge of the screen. Hover over the strip to bring it back.

Want a keyboard shortcut too? Set **Trigger** to **Both** and record a shortcut. Now you can bring Notes back with either the mouse or the keyboard.

### Check a source or jot down an idea

Keep your draft in the middle of the screen and give each of these windows a spot around it:

- **Jot down an idea.** Press a shortcut to bring up Notes, write down your thought, then press it again to hide the window.
- **Check a source.** Hover at the left edge to look up a figure in Safari. Move back to your draft and Safari slips away.
- **Check off a task at the bottom.** Hover at the bottom edge to open Reminders. Check off a task and move away to hide the list.

<p align="center">
  <a href="docs/images/applications-en.png"><img src="docs/images/applications-en.png" width="600" alt="Apps settings with Notes on the right set to Both, Safari on the left, and Reminders at the bottom"></a><br>
  <em>In this example, hover at the right edge or press ⌃⌥N to bring back Notes. The list starts empty.</em>
</p>

Hover and shortcuts keep working after you close Peek’s settings. You can also bring a window forward from Peek’s menu bar icon.

### Share an edge between windows

Keep chat at the top right and Calendar at the bottom right. Hover near the top of the right edge and only chat appears. Even if the windows overlap, a single hover brings up just one.

## Customization

### Make the windows feel right

- **Opening windows by accident?** Increase **Show delay** in **Behavior**. To slow down the slide itself, adjust **Show duration** instead.
- **Want to see more of a hidden window?** Increase **Visible strip**. It applies to the left, right, and bottom edges. Resize the window itself by dragging it as usual. Peek remembers its size.
- **Prefer to stay on the current desktop?** Turn off **Allow desktop switching** in **General**. Peek won’t switch desktops to reach a window.

### Bring a window back from the top

To hide a window completely, turn on **Top edge (experimental)** in **General**. Then go back to **Apps** and set the app’s position to **Top**. This feature is off by default.

Choose **Minimize window** for one window or **Hide application** for all windows in the app. Hover at the top edge above the window’s original position or press its shortcut to bring it back.

| [Behavior · Defaults](docs/images/behavior-en.png) | [General · Top edge on](docs/images/general-en.png) |
| :---: | :---: |
| <a href="docs/images/behavior-en.png"><img src="docs/images/behavior-en.png" width="520" alt="Behavior settings with separate delays and durations for showing and hiding windows"></a> | <a href="docs/images/general-en.png"><img src="docs/images/general-en.png" width="520" alt="General settings with the experimental top edge enabled and Minimize window selected"></a> |

## Installation

Requires an **Apple silicon Mac running macOS 13 or later**.

1. Download `Peek-VERSION-arm64-self-signed.dmg` from the [latest release](https://github.com/yinyu985/Peek/releases/latest).
2. Open the DMG, drag `Peek.app` into **Applications**, and open it from there.
3. When prompted, enable Peek in **System Settings → Privacy & Security → Accessibility** so it can move and focus windows. To return to this setting, click **Grant Access** or **View** in Peek’s **General** tab.

**If macOS blocks Peek:** This self-signed build hasn’t been notarized by Apple. First verify that the file came from the project’s release page. If you trust it, go to **System Settings → Privacy & Security**, find Peek, and click **Open Anyway**.

## Support

If Peek makes switching windows easier, you can [buy me a coffee on Ko-fi](https://ko-fi.com/yinyu985).
