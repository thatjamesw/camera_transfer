# Import architecture and local checks

The refactor starts at the local release/2.2.1 commit `fd51b9c`. The app remains one Swift Package Manager executable with no external runtime dependencies. Folder boundaries are conventions within the target.

| Directory | Responsibilities |
| --- | --- |
| App | Window and application entry point |
| Presentation | SwiftUI panels, alerts, reports and main-actor state |
| Application | Import orchestration, space preflight, duplicate decisions and progress accounting |
| Domain | Settings, plans, destination naming, transfer results and estimates |
| Infrastructure | Camera and media discovery, settings storage, disk capacity, file comparison, staged file operations and volume management |

## Import behaviour

The app takes a settings snapshot at the start of an import. The scanner reads sources concurrently. The importer processes the planned transfers serially. The destination planner supplies both preview and output paths. A file-date plan resolves the media date when building the entries. Each sidecar uses the associated media directory. Preflight, duplicate handling and transfer use that same destination.

FileTransfer coordinates access, stages a copy beside the target and checks the staged size and source attributes before committing. Cancellation before commit leaves the original in place. A move removes the source only after commit. Ejection runs after a successful, uncancelled import if enabled.

Keep filesystem access out of destination naming. Keep UI concerns out of transfer operations. The importer injects read-only planning queries, copy and capacity operations, and a volume system for failure testing. There is no separate dependency injection framework.

## Reproducing the checks

Run from the repository root on macOS. The benchmarks create temporary data and run the full regression executable three times. Coverage includes the domain, application, infrastructure and AppState-related files compiled into the regression executable. SwiftUI views and the app entry point are excluded.

```bash
./scripts/check.sh
./scripts/check.sh --benchmark
./scripts/check.sh --coverage
swiftlint lint --strict --config .swiftlint.yml Sources
./scripts/scan_swift.sh
```

The local checks used Swift 6.4.4, SwiftLint 0.65.1 and GitHub's Swift-only CodeQL bundle 2.27.7. These tools are optional for building the app. With the downloaded tools in the ignored build directory on this Command Line Tools installation, use the following commands.

```bash
DYLD_FRAMEWORK_PATH=/Library/Developer/CommandLineTools/usr/lib \
  .build/audit-tools/swiftlint lint --no-cache --strict --config .swiftlint.yml Sources
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  CODEQL="$PWD/.build/audit-tools/codeql/codeql" ./scripts/scan_swift.sh
```

The scan uses the bundled Swift extractor directly because automatic build tracing missed the native compiler on this Apple Silicon Mac. It runs the default Swift code-scanning suite, compares archived Swift files with the working tree, and writes a fresh database and SARIF report under `.build/codeql`. It does not upload results. The extractor path is specific to the macOS bundle. Keep the database private because it contains a source archive.

## Quality checks in 2.3.1

The application layer receives `ImportFileQueries` to check directory entries, follow file paths and read sizes. Keeping entry and path checks distinct preserves the handling of dangling symbolic links. The existing capacity and staged-copy closures remain injectable.

`VolumeManager` makes grouping and ejection decisions. `VolumeSystem` exposes the OS operations used by those decisions. Its macOS implementation owns diskutil and NSWorkspace calls. The fake implementation in `Tests/VolumeChecks.swift` only records requests. The manager rechecks disk identifiers before whole-disk ejection. This reduces the risk from changing mounts, though a disk number is not a permanent hardware identity.

The coverage command reads LLVM's JSON summary and enforces 75% overall line coverage and 90% for the volume manager. CI reports synthetic scan and copy timings without imposing a fixed wall-clock cutoff on shared runners. It also runs the SwiftLint configuration and a separate Swift CodeQL job. A successful scan means analysis completed. Review findings in GitHub code scanning.

The local 2.3.1 run measured 78.01% overall and 97.45% for the manager. The 2.3.0 manager included live device commands, so its 6.48% coverage used a different denominator. The new `VolumeSystem.swift` remains in the overall total with zero live adapter coverage. Real card identification, timing, disconnects and ejection still need hardware verification.

## 2.3.0 measurements

| Metric | 2.2.1 | Refactor |
| --- | ---: | ---: |
| Swift source files | 8 | 25 |
| Production lines | 3,535 | 3,600 |
| Largest file, lines | 1,212 | 395 |
| Files over 400 lines | 3 | 0 |
| Functions over complexity 10 | 4 | 0 |
| Function bodies over 50 lines | 3 | 0 |
| SwiftLint nesting violations | 0 | 0 |
| Regression executable line coverage excluding tests | 68.85% | 71.43% |
| CodeQL findings | 0 | 0 |
| Count-only scan | 17 ms | 17 ms |
| Full scan | 32 ms | 31 ms |
| Scan including preparation | 71 ms | 70 ms |
| Copy | 2.381 s | 2.366 s |
| Peak resident memory of test process | 67.9 MiB | 68.2 MiB |

SwiftLint used the four rules in `.swiftlint.yml`. CodeQL reported 8/8 and 25/25 files scanned, with zero unresolved AST nodes. The extractor logged type-mangling warnings. The archived source files were checked byte for byte. A clean report only covers the queries run against Swift production sources.

An initial three-run benchmark gave copy medians of 2.362 s and 2.555 s, with a concurrent CodeQL scan during the latter. The table uses five further pairs, alternating execution order with CodeQL idle. Copy ranges overlapped at 2.373–2.437 s and 2.350–2.404 s respectively. These local APFS measurements use 1,000 photos, 1,000 sidecars and 50 videos. Cloning and caching affect the result. The memory figure includes all regression cases, including additional cases in the refactored executable.

Added checks cover partial writes, truncated staging, retained originals and overwrite targets, folder previews across layouts and dates, dated sidecars and a local directory excluded from ejection. The optimized checks include a 512 MiB prior-import comparison and a 16 MiB non-cloned copy. The release build, five Python packaging tests, app signature and ZIP checks passed. The build helper emits a SwiftPM deprecation warning for the native build-system flag.

Before release, verify both card slots on a physical camera, the live speed and ETA display during a long copy, cancellation, and safe ejection with the destination on a separate device. Hardware behaviour and SwiftUI interaction are outside the automated coverage figures.
