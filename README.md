# Mac Taskbar

A native Swift/AppKit taskbar with window buttons, snapshot previews and an App Panel launcher. The deployment target is macOS 14+. This is a local development project; specific test results and compatibility limits live in the [knowledge wiki](docs/wiki/index.md).

## Features

- Per-display taskbars with current-desktop filtering, grouping, ordering, overflow, fixed or adaptive item widths, auto-hide and fullscreen handling.
- Window activation, native minimize/restore, close and app actions, with cached thumbnail/full-size previews and Stage Manager protection.
- App Panel Home, Categories and List browsing, search, folders, organization, app launching and removal.
- Configurable appearance with Normal and native Liquid Glass materials, keyboard shortcuts, paging and four-finger gestures.
- Optional fill/snap overlap correction and Rectangle bottom-gap compatibility.

See [taskbar and Spaces](docs/wiki/topics/taskbar-and-spaces.md), [previews](docs/wiki/topics/previews.md), [App Panel](docs/wiki/topics/app-panel.md) and [settings](docs/wiki/topics/appearance-and-settings.md) for current behavior, defaults and limits. Private system dependencies are documented in the [interface register](docs/wiki/topics/private-apis.md).

## Build and use

Read [BUILDING.md](docs/BUILDING.md) for the selected SDK, deployment target, signing, candidate packaging and installation procedure. The normal bundle command is:

```sh
bash scripts/build.sh
```

The app uses Accessibility / Device Control and Data Access for window control. Screen Recording enables captured previews. Retain the installed signing identity when updating an existing daily build. The build guide explains how to prepare a separate candidate when `dist` contains the running app.

## Project knowledge and verification

[The wiki index](docs/wiki/index.md) is the main navigation entry. [Testing](docs/wiki/testing/README.md) maps changes to current tests and maintained native fixtures. [AGENTS.md](AGENTS.md) defines the project workflow; [SCHEMA.md](docs/wiki/SCHEMA.md) defines source ingestion, knowledge queries and maintenance checks.

Historical investigations, superseded instructions and earlier UI illustrations are preserved in [the archive](docs/archive/README.md). [Third-party attribution](THIRD_PARTY.md) records reused components, source provenance and licenses.
