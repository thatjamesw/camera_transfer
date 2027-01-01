# Camera Media Importer

## Architecture

This is a native macOS 13+ SwiftUI app with a single SwiftPM executable. Keep the existing dependency-free runtime unless a change calls for a new dependency. Work in `Sources/CameraFileSortSwift`.

- **App** owns the application entry point and window setup.
- **Presentation** owns SwiftUI views, alerts and main-actor state. Keep long-running scans, copies and disk commands off the main actor.
- **Application** coordinates scans, imports, preflight, cancellation and progress. Inject external operations at the importer boundary. Use `ImportFileQueries` for planning, the existing capacity and staging closures for transfers, and `VolumeSystem` for ejection.
- **Domain** owns the models, folder naming rules and estimates. Keep these deterministic and free of UI and hardware access. Use `DestinationPlanner` for both previews and actual destinations.
- **Infrastructure** owns file coordination, camera discovery, comparison, settings and macOS disk access. Keep ejection policy in `VolumeManager` and macOS calls in `MacVolumeSystem`.

Preserve the bundle identifier and saved preferences. Keep compatibility with existing settings and custom device folders. Use the existing SwiftLint limits of 400 lines per source file, 50 lines per function body, cyclomatic complexity 10 and nesting level 3.

## Media safety

- Plan media and sidecars together. Check destination capacity before writing. Reject source/destination overlap, unsafe names and output paths that escape the device directory.
- Retain serial coordinated transfers. Stage beside the destination, validate the staged copy and source attributes, then commit. Delete a move source only after commit succeeds. Cancellation and failed staging must preserve originals and any previous destination.
- Never count skipped bytes as transferred. Verify content before treating an earlier import as identical. Preserve the selected duplicate policy for same-day conflicts.
- Skip automatic ejection on failed or cancelled imports. Protect the destination and other mounted volumes on its disk. Check eligibility and revalidate the whole-disk identifier before ejection.
- Use disposable directories for tests. Use simulated volumes for ejection tests. Do not exercise real eject commands or move user photos in an automated test.

## Verification

Run the checks relevant to the change from the repository root on macOS. Add regression cases for changed behaviour and failure paths. See [architecture and local tools](docs/ARCHITECTURE.md) for SDK and tool setup.

```bash
swiftlint lint --strict --config .swiftlint.yml Sources
./scripts/check.sh --performance
./scripts/check.sh --coverage
./scripts/build_app_bundle.sh
python3 -m unittest discover -s Tests -p 'test_*.py'
python3 scripts/verify_app_bundle.py
```

- The coverage check requires at least 75% line coverage across the regression executable's production sources and 90% in `VolumeManager.swift`. Views and the app entry point are outside the harness. Keep new non-view presentation files used by the harness in its compile list.
- Use `./scripts/check.sh --benchmark` for three timed runs when changing performance-sensitive paths. Compare like-for-like runs. Synthetic APFS copies can be clones and do not predict camera throughput.
- Use `./scripts/scan_swift.sh` for a local Swift CodeQL scan. Keep scan databases, local tools and build outputs under ignored directories. Validate workflow changes with `actionlint`.
- Report tests that were not run and distinguish simulated results from physical camera testing.

## Packaging

The version comes from `APP_VERSION` in `scripts/build_app_bundle.sh`. Update the README when changing it. Verify a planned tag with `python3 scripts/verify_app_bundle.py vX.Y.Z` using the actual version. The default local build is ad hoc signed. Preserve the distinction between local packaging, installation and publication.
