<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/circa-night.jpg">
    <img src="docs/media/circa-day.jpg" alt="Circa" width="100%">
  </picture>
</h1>

<p align="center">
  <strong>A Mac browser that keeps your place.</strong><br>
  Free and open source. Built with Swift, AppKit and Chromium.
</p>

<p align="center">
  <a href="https://github.com/okafrancois/circa/releases/latest/download/Circa.dmg"><b>Download for macOS</b></a> ·
  <a href="https://circabrowser.com">circabrowser.com</a> ·
  <a href="https://circabrowser.com/changelog">What’s new</a> ·
  <a href="https://github.com/okafrancois/circa/issues">Report an issue</a>
</p>

<p align="center">
  <a href="https://github.com/okafrancois/circa/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/okafrancois/circa?label=release"></a>
  <img alt="macOS 15+, Apple silicon" src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20silicon-lightgrey">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/github/license/okafrancois/circa"></a>
</p>

<p align="center">
  <img src="docs/media/circa-demo.gif" alt="Circa switching between three coloured Spaces, then opening a second page side by side from the Command Bar" width="760">
</p>

Switch from a code review to planning a weekend away. Each Space keeps its own tabs, folders and pins. Give it a name, an icon and a color so you can find it at a glance.

Press <kbd>⌘</kbd> <kbd>T</kbd> to find an open tab, search your history or run a command. Open a link in Peek for a quick look, or put two pages side by side in Split View.

**Preview software.** Circa ships signed, notarized releases with automatic updates. Features, website and extension compatibility, and performance are still evolving.

## Install

1. [Download Circa for Mac](https://github.com/okafrancois/circa/releases/latest/download/Circa.dmg).
2. Open the DMG and drag Circa to Applications.
3. To make it your default browser, select Circa in System Settings › Desktop & Dock › Default web browser.

Requires **macOS 15 or later and Apple Silicon**. Releases are Developer ID signed and notarized by Apple. Circa downloads updates in the background and offers a restart when ready. You can also use Circa › Check for Updates… . Updates are verified by [Sparkle](https://sparkle-project.org).

## Inside Circa

| Feature | What it does |
|---|---|
| Spaces and profiles | Group tabs by task and use profiles to separate sign-ins |
| Favorites, pinned tabs and folders | Keep the sites you return to within reach |
| Rich tab previews | Hover over a tab for a sharp cached preview and quick pin, Favorite, Split and Assistant actions |
| Command Bar | Open pages, find tabs and history, and run browser actions |
| Split View | Work with pages side by side |
| Peek and Little Circa | Take a quick look in a preview or a small window |
| Themes | Choose colors, gradients and grain for each Space |
| Library | Return to history, downloads and archived tabs |
| Chromium extensions | Use compatible browser extensions |
| CSS and JavaScript Boosts | Customize sites with edits you control |

## Optional AI

AI starts **off**. Choose an available provider in Settings: Codex, Claude Code, or Apple's on-device model on a supported Mac. No Circa account is required; external providers use their own accounts and availability limits.

- Ask about a chosen page in the sidebar, or use Ask in Find.
- Get writing help and link summaries, tidy tab titles and downloads, and organize Today tabs.
- Save reusable prompts as Skills and generate staged CSS or JavaScript Boosts.
- Start a Browser Errand from the Command Bar. Each proposed page action needs a fresh **Allow Once**; Stop keeps the task's tabs.

Generated edits are reviewed before applying. Page access follows your AI settings and site exclusions.

## Bring your browsing with you

Use Circa's import commands to move supported data from another browser into a new profile. Available categories depend on the source browser and its export format. Review the import summary before proceeding.

Compatible internal Manifest V3 extension packages can be restored into fresh profiles. Extension settings, local storage, sign-ins and private-browsing grants are not transferred. Safari and Firefox extensions are not imported.

## Keyboard

A few everyday shortcuts; see the [full default shortcut reference](docs/shortcuts.md), grouped by menu. Customize supported bindings in Settings › Shortcuts.

| Shortcut | Action |
|---|---|
| <kbd>⌘</kbd> <kbd>T</kbd> | Open the Command Bar for a new tab |
| <kbd>⌘</kbd> <kbd>L</kbd> | Edit the current URL |
| <kbd>⌘</kbd> <kbd>W</kbd> | Close the current tab |
| <kbd>⌘</kbd> <kbd>D</kbd> | Pin or unpin a tab |
| <kbd>⌘</kbd> <kbd>S</kbd> | Show or hide the sidebar |

## Your data

Circa does not require a browser account. Local profiles hold your browsing state; optional iCloud organization sync is controlled in Settings. Passwords and cookies use the Chromium store with macOS Keychain-backed encryption.

AI is optional. When you request an AI feature, the selected provider processes the context permitted by your settings. An external provider's own data policies apply.

## Build from source

Use an Apple Silicon Mac with Xcode 27 (Swift 6.4 and the macOS 27 SDK), Git and Python 3.10+. Published applications still target macOS 15+. To compile the shared modules and the WebKit development executable:

```sh
swift build --package-path native
```

The Chromium product is built separately with CMake 3.26+, Ninja and the patched CEF distribution pinned for this checkout. Engine binaries and signing credentials are not included. See the [build guide](docs/release/building.md), [architecture](docs/native-port/orbit-architecture.md) and [release pipeline](docs/release/pipeline.md).

Tests use synthetic data and a mock Keychain. Internal modules, tooling paths and bundle identifiers retain the Orbit name. Browser code lives in `native/`, release tools in `scripts/` and `release/`, and the static website in `web/`.

## Contribute

Bug reports and pull requests are welcome. Most of the code builds without the Chromium engine. See [CONTRIBUTING.md](CONTRIBUTING.md) and the [good first issues](https://github.com/okafrancois/circa/labels/good%20first%20issue).

## License

[MIT](LICENSE), Copyright (c) 2026 Okatech. Dependencies retain their own licenses; see [third-party notices](THIRD_PARTY_NOTICES.md).
