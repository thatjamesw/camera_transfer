# Camera Media Importer

Native macOS SwiftUI app for importing camera cards and other removable media into organized destination folders.

## New in 2.3.1

- Before ejecting a whole disk, the importer now checks that the mounted volumes still report the expected disk identifier. If the identifier changes or can no longer be confirmed, the importer reports the issue and leaves the device mounted.
- New automated tests simulate dual-slot cameras, unrelated drives, destination volumes, disconnections, cancellation and eject errors without ejecting physical devices.

## New in 2.3.0

- The destination preview and importer now share folder naming rules. Each photo or video and its sidecars use the same planned directory throughout space checks, duplicate handling and transfer.
- The app separates import planning, file operations and the user interface. Existing settings and the live transfer readout carry over from 2.2.1.

## New in 2.2.1

- During import, the Run panel shows average MB/s, bytes transferred out of the current total, and estimated time remaining below Overall. Both bars advance during large copies. Speed and time estimates start after one second of copying. Skipped files reduce the total. Speed measures logical bytes, so local clones and caching can inflate it.

## New in 2.2.0

- Before copying or moving files, the importer checks free space on each destination volume. It includes sidecars and counts a full staged copy for overwrites. If space looks tight, it accounts for skipped duplicates and byte-verified prior imports. If capacity is unavailable or insufficient, the import stops before any files transfer. This estimate uses file sizes. Filesystem overhead and other writes can still affect free space.
- Choose **Cancel Import** during preparation or transfer. If macOS is copying a large file, wait for the current copy operation to return. The importer discards uncommitted temporary files, keeps completed transfers and skips automatic ejection. Completed moves stay at the destination. Check **Last import report** for totals and errors before retrying.

- Mounting a camera can select the matching profile for both card slots. Scan Media retries detection and leaves the source selection intact.
- The completion dialog shows transfer totals, elapsed time, issues and a shortcut to the device folder. Last import report keeps the full text available for copying.
- Media counts skip transfer planning, sidecar collection and sorting. Imports keep deterministic file order and duplicate checks.

## What It Does

- Detects mounted removable volumes under `/Volumes` using common camera roots like `DCIM`, `PRIVATE`, `AVCHD`, `MP_ROOT`, `M4ROOT`, `XDROOT`, `CLIP`, and `CONTENTS`.
- Lets you add manual sources with `Choose Source…` for drones, SSDs, or other folders that are not auto-detected.
- Imports photos, videos, or both into date-based folders.
- Supports common camera, drone, action camera, and 360 media from brands such as Canon, Nikon, Sony, Fujifilm, Ricoh/Pentax, DJI, GoPro, Insta360, Panasonic, Olympus/OM System, Leica, Hasselblad, and RED.
- Carries matching same-folder sidecar files such as `.xmp`, `.xml`, `.srt`, `.lrf`, `.lrv`, `.thm`, and `.wav` along with their primary media file.
- Copies or moves selected media.
- Supports duplicate handling: prompt, skip, keep both, or overwrite.
- Supports destination modes:
  - separate `photo` / `video` folders
  - one shared folder
  - custom folder names
- Supports date source modes:
  - import date
  - file date
  - none
- Shows per-card and overall progress.
- Watches mount, unmount, and rename events from macOS and refreshes sources automatically.
- Uses native macOS eject handling after transfer and reports eject failures in the completion dialog.
- Checks existing destination paths for duplicates; old import manifests cannot cause missing files to be skipped.
- Ejects matching camera companion volumes, such as `PMHOME`, when they belong to the same removable device.

## Interface

The app version appears beside its name in the header and comes from the bundle version set by `scripts/build_app_bundle.sh`.

After an import, **Last import report** in the header shows the full result, including every failed source/destination path and eject issue. Use **Copy report** to copy the complete text. The latest report remains available after dismissing the completion dialog, until the app quits or another import finishes. Import scan failures also retain their complete error list.

The app is organized around three workflow areas:

- `Sources`: detected camera cards, manually chosen source folders, scan action, and source summary.
- `Destination`: destination folder, folder organization, date pattern, output preview, and transfer settings.
- `Run`: current status, per-card and overall progress, current file, import action, and open destination action.

The default window opens at a fitted native size so the controls are visible without scrolling. If you manually resize the window shorter, the main setup and run areas fall back to scrolling rather than clipping controls.

## Current Workflow

1. Connect one or more SD cards, camera volumes, or external drives.
2. Optionally use `Choose Source…` to add a manual source folder or drive.
3. Select the sources to import from.
4. Check the device in Sources. When macOS mounts a camera or card, the app checks the USB product name associated with each mounted volume. Both slots of a connected camera can match even when one has no photos. For unknown USB devices it checks the disk model, volume name and a small sample of photos in DCIM. Refresh and Scan Media both retry detection. Scan Media keeps the selected sources and switches the profile if all selected sources match. To use a different profile, choose it after scanning. For the Sony A1 II, use USB Mass Storage mode. The app selects a device only when all selected sources match the same profile. Otherwise it keeps the current choice. Check it before importing, especially for cards reused across cameras.
   - For video-only or unidentified cards, select just one card, choose the device and enable **Remember device for this card**. This overrides detection until unchecked. The option needs a volume UUID and may need setting again after formatting.
5. Choose your import folder once, such as `/Volumes/kuva/import`. It is remembered automatically. Use `Change…` to choose a different folder.
6. Review the output. Expand `Import options` to adjust organization, dates, media, duplicate policy, or eject behavior.
7. Optionally scan media to preview counts.
8. Click `Import`.

## Import Behavior

- In `Manage devices`, use `Edit` to set a separate target folder name (for example, display name `DJI Pocket 4 Pro` with folder `djipocket4pro`). Leave it blank for the automatic name without spaces. Changes affect future imports; existing folders are not renamed or moved. On case-insensitive disks, changing only capitalization may reuse the existing folder with its original spelling.
- Destination folders are created automatically when needed.
- Duplicate detection checks destination paths and filename collisions in the same pending import. Matching filename, size, or timestamp alone is not treated as proof of a previous import.
- With `Import date`, files with matching names in other folders under the selected device's photo/video destinations are compared byte for byte. Identical existing copies are automatically skipped, including sidecars, so an unformatted card does not repeat yesterday's import. This reads the matching files and can take time for large videos. Missing or changed copies are imported again. Skipped sources remain on the card even in move mode.
- Related sidecars are imported only when they share the same base filename as a matched photo or video file in the same folder.
- `Skip` leaves duplicate files untouched.
- `Keep both` writes a numbered filename such as `IMG_0001_1.JPG`.
- `Overwrite` replaces the existing destination file.
- Source selection and import settings are locked while an import is running.

## Supported Media

Photo and raw formats include common JPEG/HEIF/TIFF/PNG files plus camera raw formats such as `.arw`, `.cr2`, `.cr3`, `.dng`, `.gpr`, `.insp`, `.nef`, `.nrw`, `.orf`, `.pef`, `.raf`, `.raw`, `.rw2`, `.sr2`, `.srf`, and `.x3f`.

Video formats include `.mp4`, `.mov`, `.mxf`, `.mts`, `.m2ts`, `.insv`, `.braw`, `.crm`, `.r3d`, `.avi`, `.m4v`, `.mpeg`, and related camera/video container formats.

## Build

Build a standalone `.app` bundle:

```bash
./scripts/build_app_bundle.sh
```

The helper uses Swift's native build system and forwards additional build arguments. To select a specific installed SDK, use `./scripts/build_app_bundle.sh --sdk /path/to/MacOSX.sdk`.

Output:

- `dist/Camera Media Importer.app`
- `dist/Camera Media Importer.zip`

See the [architecture and measurements](docs/ARCHITECTURE.md) for the source layout, baseline and local CodeQL instructions.

Run filesystem regression checks through the shell helper. Use the optional modes for a coverage report or three timed runs with memory statistics.

```bash
./scripts/check.sh
./scripts/check.sh --coverage
./scripts/check.sh --benchmark
```

Verify a built app and ZIP, optionally checking the intended release tag:

```bash
python3 scripts/verify_app_bundle.py
python3 scripts/verify_app_bundle.py v2.3.1
python3 -m unittest discover -s Tests -p 'test_*.py'
```

GitHub Actions runs SwiftLint, regression and performance checks, line coverage, package verification and Swift CodeQL analysis on pushes to `main`, pull requests, version tags and manual runs. The macOS 15 jobs use Xcode 16.4. The job summary includes synthetic timing results and coverage. See [the architecture notes](docs/ARCHITECTURE.md) for thresholds and scope.

Tagged builds must match the bundled version. After verifying the signatures, metadata and executable, the packaging job retains the ZIP as a workflow artifact for 14 days. The workflow does not publish releases or perform notarization.

The bundle build reuses the approved `assets/AppIcon.icns`. If it is missing, the icon build prepares it from `assets/app_icon.png` with an 824px tile centered on a 1024px canvas. Icon preparation failures stop packaging.

## Distribution Notes

If you share the app zip with other Macs, Gatekeeper may block it unless it is signed and notarized.
The shell build signs the app with the Hardened Runtime and verifies the signature before packaging it with macOS `ditto`. Local builds use ad-hoc signing. Set `CAMERA_SIGN_IDENTITY` to a Developer ID Application identity for distribution signing; Apple notarization remains a separate release step.

## Settings Storage

Settings are stored in the `com.jameswright.camerafilesort` `UserDefaults` domain under:

- `CameraFileSortSwift.Settings`
- `CameraFileSortSwift.DefaultRoot`

Older versions wrote `.camera_transfer_manifest.json` inside target folders. These legacy files are no longer read or written; they may be removed with the uninstall helper.

## Uninstall

The uninstall helper dry-runs by default so you can inspect what would be removed:

```bash
./scripts/uninstall.sh
```

Remove app preferences and known preference plist files:

```bash
./scripts/uninstall.sh --apply
```

Remove a destination manifest from a known import root:

```bash
./scripts/uninstall.sh --manifest-root "$HOME/Pictures/imports" --apply
```

Search common user media folders for `.camera_transfer_manifest.json` files and remove them:

```bash
./scripts/uninstall.sh --scan-manifests --apply
```

Also remove app bundles from `/Applications` and `dist`:

```bash
./scripts/uninstall.sh --remove-app --apply
```

## Defaults

- Destination: saved default on launch, or empty if none is saved
- Target: Misc initially; remembers your selected model
- Date format: `MMddyyyy`
- Action: copy
- Duplicates: prompt
- Eject after transfer: true
- Destination mode: separate folders
- Media selection: photo + video

## Notes

- Auto-detection is focused on removable media and common camera folder structures.
- Manual sources broaden support for devices like drones, SSDs, and other media folders.
- If no saved default destination exists, the destination field now starts empty on launch.
- The app bundle name is `Camera Media Importer`, while the Swift package and executable target remain `CameraFileSortSwift`.

## Target folders

With base `/Volumes/kuva/import` and target `Sony A1 II`, separate layout writes to `/Volumes/kuva/import/SonyA1II/photo` and `video`, followed by the date folder when enabled. Shared and custom layouts also live below the selected target. Choose the base import folder once, rather than an existing model folder. The selected target applies to all sources in that import; import different models in separate runs.

Existing preferences remain readable. The last temporary destination no longer overrides the saved default. The destination is now one remembered import folder; there is no separate default-setting step.

## Manage devices

Use **Manage devices…** below the device picker in Sources to add, rename, or remove devices. New devices are selected automatically. Names must be unique and valid folder names. Renaming changes the folder used for future imports; existing folders and media are untouched. Removing a device only removes its list entry. Keep at least one device. The device list and selection are saved automatically, and existing built-in selections are preserved on upgrade.

Device display names retain spaces, while generated folder names omit whitespace: `Sony A1 II` → `SonyA1II`. Existing folders are not renamed. New or renamed devices cannot share the same generated folder name.
