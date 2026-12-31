<p align="center">
  <img src="docs/icon.png" width="96" alt="SuperRightClick app icon">
</p>

# SuperRightClick · 超右

[简体中文](README.md) · [Website](https://zccxl.github.io/super-right-click/en/) · [Privacy](PRIVACY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

Select files in Finder and press **⌥R**. Press `R` to preview a batch rename, `F` to process images or merge PDFs, or `Z` to undo the last supported operation. Common actions also appear in the Finder context menu.

**[Download 3.4.2 for Mac](https://github.com/zccxl/super-right-click/releases/download/v3.4.2/SuperRightClick-3.4.2.dmg)** · [SHA-256 checksum](https://github.com/zccxl/super-right-click/releases/download/v3.4.2/SuperRightClick-3.4.2.dmg.sha256) · [All releases](https://github.com/zccxl/super-right-click/releases)

Requires **macOS 14 or later** on Apple Silicon or Intel. Built with Swift, AppKit and SwiftUI. File processing runs locally. Choose English or Simplified Chinese in Settings, or follow your system language by default.

<p align="center">
  <img src="docs/demo-en.gif" width="640" alt="Press F to compare estimated sizes, convert three PNGs to JPG and undo the conversion to keep only the original files">
</p>

[View a still image of the Quick Panel](docs/quick-panel-en.png)

## Install 3.4.2

The DMG contains a locally signed app without Apple notarization. You can use the download without a developer account. Some Macs restrict locally signed apps and Finder extensions.

1. Save the DMG and its matching checksum file to the same directory. Open Terminal in that directory, run the following command and check for `OK`.

   ```sh
   shasum -a 256 -c SuperRightClick-3.4.2.dmg.sha256
   ```

2. Open the DMG, drag SuperRightClick to Applications, eject the image and launch it from Applications. When upgrading, let file operations finish and quit the previous version first.
3. If macOS cannot verify the developer, check the source and checksum. Use **Open Anyway** for SuperRightClick in System Settings → Privacy & Security if offered. Keep system-wide protections enabled. Stop if macOS reports malware or a damaged app. [Apple’s installation guide](https://support.apple.com/en-us/102445)
4. In **Getting Started**, enable the Finder extension. Try the context menu in a temporary folder. Reopen the guide at any time from the menu bar under SuperRightClick → Settings → Getting Started.
5. Press `⌥R` in Finder and allow Finder automation when prompted to read the selection. Press `R` to retry if the prompt delayed the panel. Open at Login, Accessibility and Full Disk Access are optional. [Permissions and removal](PRIVACY.md)

### Check for updates

In 3.1.1 and later, choose **Check for Updates…** from the menu bar or open **Settings → General → Software Updates**. Automatic checks are off by default. When enabled, the app checks GitHub for stable releases at most once every 24 hours. A dot on the menu bar icon signals an update. You can read the notes, defer the reminder, skip a version or choose **Download on GitHub** to install the update manually. If you’re on 3.1.0, follow the steps above to install 3.4.2 directly.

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

### What’s new in 3.4.2

- **Batch rename and transfers.** A single edit updates the preview immediately. Rapid edits are grouped together. SuperRightClick checks large selections in parallel and resolves name conflicts in selection order.
- **PDFs and Delivery Checklist.** Long PDF lists load rows as you scroll. Photo-only PDF exports write one page at a time to reduce peak memory use. Reordering a split delivery reuses privacy checks for unchanged files. Run a manual check to scan them again.
- **Finder and ZIP files.** Context menus send less configuration data. SuperRightClick reads the ZIP directory in chunks to reduce memory use before extraction.
- **Winc.** Choose Winc as your default editor in **Settings → Open With** and press `E` in the Quick Panel to open your selection.

### What’s new in 3.4.1

Two new options are available in **Settings → General**.

- **Language** lets you choose System Default, 简体中文 or English. Settings switches immediately, and Finder uses your choice the next time you open a context menu. Custom template and folder names are preserved.
- **Action Feedback** defaults to Show All. Choose Issues Only to hide success and progress messages, or Off to silence action feedback. Undo remains available from the menu bar and Quick Panel. Delete confirmations, Selection Info and manual update results still appear.

### What’s new in 3.4.0

**Transfer preview** appears when moving, copying or pasting across volumes, when names collide or when files change. Review both paths and select which items to process. Items skipped during a paste stay in the cut list. If a destination becomes occupied, select it again.

**Delivery Checklist** accepts files dropped on a row to replace a document or between rows to insert one. If a file added from Finder matches a single empty requirement, press Return to fill it or dismiss the suggestion to keep both rows.

1. Select PDFs or still images in Finder. Choose **Add to Delivery Checklist** or press `⌥R`, then `J`. Add more files from other folders. Reopen the window from the menu bar or by right-clicking an empty area in Finder.
2. Use **Add Requirement** for missing documents. Attach files, adjust the order and check page ranges, duplicates and source folders. Deselect **Include in PDF** to keep a signed original separate.
3. Enter a file name and a size limit. The default is 5 MB. Leave the limit blank for unrestricted size. The app checks the actual size of a temporary PDF. If needed and enabled, compression targets image pages and preserves PDF text. If the result still exceeds the limit, the app shows the excess.
4. Select a document and choose **Replace** to review page and size changes. Save the next version under a new name or in another folder. Undoing the export moves that version to the Trash.

You can cancel an export in progress. Keep PDFs with conflicting form fields separate to preserve their values. Photo pages strip location, author and description metadata. HEIC photos are converted to high-quality JPEGs. Source PDF pages may still contain metadata and annotations.

**Split Delivery** lets you share a cover page with both a client and your team while keeping a quote internal. Click **Split…** in the checklist and select the cover in both **External** and **Internal**. In **Internal**, select the quote and mark it **Internal only**. Remove the quote and any hard links to it from **External** before exporting.

1. Each version includes the files you select. Press Space to toggle a selection and `⌥↑` or `⌥↓` to reorder it. Select **Attachment** to copy an original file with its metadata, which may include authors, locations, Finder comments and download URLs. Each active version needs at least one page in its PDF.
2. Set a PDF name and size limit for each version. The estimate uses file formats and source sizes. The app checks the actual combined size of the PDF and attachments for each version. Review and acknowledge any privacy notices for the external version.
3. Choose **Export Changes…** and select a folder. Replacing the shared cover updates both versions. Replacing the quote updates only the internal version. Once all checks pass, the app saves the batch in a new folder. Undo moves that folder to the Trash.

The checklist and split settings stay in memory until the app quits. Choose **More → Reset Files, Keep Requirements** to reuse names, order, assignments and internal restrictions. The system clipboard stays available.

## Participate

[Contributing](CONTRIBUTING.md) · [Report a bug or request a feature](https://github.com/zccxl/super-right-click/issues/new/choose) · [Report data loss or security issues privately](SECURITY.md)

[MIT License](LICENSE) · Copyright © 2026 zccxl
