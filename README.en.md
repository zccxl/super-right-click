<p align="center">
  <img src="docs/icon.png" width="96" alt="SuperRightClick app icon">
</p>

# SuperRightClick · 超右

[简体中文](README.md) · [Privacy](PRIVACY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

Select files in Finder and press **⌥R**. Press `R` to preview a batch rename, `F` to process images or merge PDFs, or `Z` to undo the last supported operation. Common actions also appear in the Finder context menu.

<p align="center">
  <img src="docs/quick-panel.png" width="532" alt="Quick panel with three sample images selected and F highlighted for conversion or compression">
</p>

The app runs file operations locally using Swift, AppKit and SwiftUI. It targets **macOS 14 or later** and builds for both Apple Silicon and Intel. The app UI is currently in Simplified Chinese.

## Get started

The public source is based on 3.0.1. Build from source below or check [Releases](https://github.com/zccxl/super-right-click/releases) for packaged builds when available. GitHub's **Code → Download ZIP** contains the source tree.

### Build from source

Install full Xcode and XcodeGen. Compiling the three targets and running the core tests requires no signing certificate.

```sh
git clone https://github.com/zccxl/super-right-click.git
cd super-right-click
brew install xcodegen
make build
make test
```

To use the Finder extension, sign the app and extension with the same local code-signing identity. Keychain Access can create an identity for local development. Run `security find-identity -v -p codesigning` to list valid identities.

Replace the example name with your certificate name. This replaces SuperRightClick in Applications and restarts Finder. Let any active file operations finish first.

```sh
SIGN_IDENTITY="SuperRightClick Local" make install
```

See [local signing, testing and packaging](CONTRIBUTING.md).

### Using a locally signed test build

If a release provides an unnotarized DMG, verify the source first. Save the DMG and its matching `.dmg.sha256` file to the same directory. In that directory run `shasum -a 256 -c filename.dmg.sha256` with the actual filename and check for `OK`.

1. Open the DMG, drag the app to Applications, eject the image and launch the app from Applications.
2. If macOS cannot verify the developer, confirm the source and integrity, then use the app-specific **Open Anyway** option under System Settings → Privacy & Security if offered. Keep system-wide protections enabled. Stop if macOS reports malware or a damaged app. [Apple's installation guidance](https://support.apple.com/en-us/102445)
3. Open the SuperRightClick menu bar item → Settings (设置) → General (通用) → Finder extension (访达扩展). Enable the extension and check the context menu in a temporary folder. Allow Finder automation when prompted for ⌥R. Press `R` to retry if the panel timed out during authorization.

A local signature may be restricted by another Mac's security policy. Check Finder integration separately after the app opens. Full Disk Access is optional for some protected locations. [Permissions, storage and uninstalling](PRIVACY.md)

## Try it on sample files

Copy a few files into an empty folder. Select the copies and press `⌥R`, then `R`. Add numbering, check the preview and apply with `⌘↩`. Return to Finder and press `⌥R`, then `Z` to restore the original names.

| Key in the panel | Action |
| --- | --- |
| `W` | Create a text, Markdown, Office or custom file |
| `R` | Preview batch renames, extensions and conflicts |
| `F` | Convert or compress images, or reorder and merge multiple PDFs |
| `Q` | Copy an absolute, home-relative, shell-escaped or Markdown path |
| `S` / `C` / `G` | Move to a folder, copy to a folder or open it |
| `1` – `5` | Move to a recent or pinned folder shown in the panel |
| `A` | Compress files or extract ZIP archives |
| `Space` | Search actions |
| `Z` | Undo the last supported operation |

**One undo record is kept in memory until the app quits.** File identity and change checks can prevent undo when a file has been replaced, edited or moved into a conflicting location. Permanent deletion is irreversible.

## Participate

[Contributing](CONTRIBUTING.md) · [Report a bug or request a feature](https://github.com/zccxl/super-right-click/issues/new/choose) · [Report data loss or security issues privately](SECURITY.md)

[MIT License](LICENSE) · Copyright © 2026 zccxl
