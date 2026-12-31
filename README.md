<p align="center">
  <img src="docs/images/icon.webp" width="96" alt="">
</p>

<h1 align="center">Your Mac. Finally&nbsp;multitasking.</h1>

<p align="center"><strong>ProperMultitask</strong> is a free, open-source taskbar and app launcher for macOS.</p>

<p align="center">
  <a href="https://github.com/kiteretsu903/ProperMultitask-for-Mac/releases/latest"><strong>Download for Mac</strong></a>
  &nbsp;&nbsp;&nbsp;
  <a href="https://proper-multitask.com/">Website</a>
  &nbsp;&nbsp;&nbsp;
  <a href="https://proper-multitask.com/features/">All Features</a>
</p>

![Three abstract images open in Preview, each with its own thumbnail above the taskbar](docs/images/window-previews.webp)

Hover over an app on the taskbar to preview its open windows. Click a thumbnail to switch to that window.

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/app-panel.webp" alt="App grid with a search field and a Creative folder">
      <br><strong>App Panel</strong><br>
      Press the right Command key twice to search your apps or browse folders and categories.
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/window-gestures.webp" alt="Four-finger gesture tiling Safari and Finder side by side">
      <br><strong>Window Gestures</strong><br>
      Swipe left or right with four fingers to tile a window. You can change what each swipe does.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <img src="docs/images/window-switcher.webp" alt="Finder selected between Safari and Notes">
      <br><strong>Window Switcher</strong><br>
      Press <kbd>⌘</kbd> <kbd>Tab</kbd> to switch between windows, even within the same app.
    </td>
    <td valign="top">
      <img src="docs/images/running-apps.webp" alt="Running apps grouped by whether they have open windows">
      <br><strong>Running Apps</strong><br>
      Stop background apps individually. Use Quit Windowless to quit apps with no open windows.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <img src="docs/images/clipboard.webp" alt="A link, an image and a note in clipboard history">
      <br><strong>Clipboard</strong><br>
      Search and paste earlier clips. Clipboard history is off by default and encrypted on your Mac.
    </td>
    <td valign="top">
      <img src="docs/images/stickies.webp" alt="A grocery list pinned outside the notes panel">
      <br><strong>Stickies</strong><br>
      Write Markdown notes from the taskbar. Pin a note to keep it above other windows.
    </td>
  </tr>
</table>

## Installation

Requires a Mac with Apple silicon running macOS 14 or later. Liquid Glass requires macOS 26 or later. On macOS 14, window gestures require Rectangle.

Open the downloaded `.dmg` and double-click ProperMultitask. It installs itself in Applications.

During setup, grant window control permission to switch and arrange windows. For thumbnails, enable **Screen Recording**. Previews stay in memory on your Mac.

## Building from source

With Xcode 27.3 or later installed, run this command from the repository root for a local test build.

```sh
PROPERMULTITASK_SIGN_IDENTITY=- \
  bash scripts/build.sh
```

The script creates `dist/ProperMultitask.app`. This ad hoc build can’t access the app’s private Keychain group.

With a matching Apple Development certificate and provisioning profile, run `bash scripts/build.sh`. Keep the same signing identity across updates to preserve macOS permissions.

---

[Privacy Policy](PRIVACY.md) &nbsp;&nbsp; [Security](SECURITY.md) &nbsp;&nbsp; [GPLv3](LICENSE) &nbsp;&nbsp; [Credits](THIRD_PARTY.md)
