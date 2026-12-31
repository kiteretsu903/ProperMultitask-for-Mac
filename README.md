# ProperMultitask

A native Swift/AppKit taskbar with window buttons, snapshot previews and an App Panel launcher. The deployment target is macOS 14+.

[Privacy Policy](PRIVACY.md) and [Security](SECURITY.md) cover data storage, permissions, and how to report a vulnerability privately.

## Features

- Per-display taskbars with current-desktop filtering, grouping, ordering, elastic capsule widths with icon-only fallback and overflow, auto-hide and fullscreen handling.
- Window activation, native minimize/restore, close and app actions, with cached thumbnail/full-size previews and Stage Manager protection.
- App Panel Home, Categories and List browsing, search, folders, organization, app launching and removal.
- Configurable appearance with Normal and native Liquid Glass materials, keyboard shortcuts, paging and four-finger gestures.
- Optional fill/snap overlap correction and Rectangle bottom-gap compatibility.

## Build and use

The build uses Xcode’s asset compiler to package the Icon Composer artwork in `dist/ProperMultitask.app`.

```sh
bash scripts/build.sh
```

The app uses Accessibility / Device Control and Data Access for window control. Screen Recording enables captured previews. Retain the installed signing identity when updating an existing daily build.

[Third-party attribution](THIRD_PARTY.md) records reused components, source provenance and licenses.
