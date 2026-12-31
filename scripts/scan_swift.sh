#!/usr/bin/env bash
# Local only. Use a fresh compiler invocation so cached objects cannot hide files.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
cli="${CODEQL:-codeql}"
out="${1:-.build/codeql}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d "$out/scan.XXXXXX")"
export SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path)}"
export SCAN_TARGET="$(uname -m)-apple-macosx13.0"
export SCAN_WORK="$work"
cat > "$work/build.sh" <<'BUILD'
#!/usr/bin/env bash
set -euo pipefail
files=()
while IFS= read -r -d '' file; do files+=("$file"); done < <(find . -name '*.swift' -print0)
# Invoke the bundled extractor explicitly. Compiler tracing under Rosetta
# can miss the native swift-frontend supplied by Command Line Tools.
swift="$CODEQL_EXTRACTOR_SWIFT_ROOT"
"$swift/tools/$CODEQL_PLATFORM/extractor" -resource-dir "$swift/resource-dir/$CODEQL_PLATFORM" \
    -sdk "$SDKROOT" -target "$SCAN_TARGET" -module-name CameraFileSortSwift \
    -parse-as-library -c "${files[@]}" -o "$SCAN_WORK/app.o"
BUILD
chmod +x "$work/build.sh"
"$cli" database create "$work/db" --language=swift --source-root="$root/Sources" --command="\"$work/build.sh\""
"$cli" database analyze "$work/db" swift-code-scanning.qls --format=sarif-latest --output="$work/results.sarif" --threads=4
python3 - "$work/results.sarif" <<'PY'
import json, pathlib, sys, zipfile
root = pathlib.Path("Sources").resolve()
archive = pathlib.Path(sys.argv[1]).parent / "db/src.zip"
with zipfile.ZipFile(archive) as sources:
    files = list(root.rglob("*.swift"))
    for path in files:
        if sources.read(str(path).lstrip("/")) != path.read_bytes():
            raise SystemExit(f"CodeQL source mismatch for {path}")
print(f"Verified {len(files)} Swift sources in the database")
with open(sys.argv[1]) as report:
    runs = json.load(report)["runs"]
if not runs:
    raise SystemExit("Empty CodeQL report")
print(sum(len(run["results"]) for run in runs), "results in", sys.argv[1])
PY
