#!/usr/bin/env bash
# Single fail-closed verification entrypoint for Ballast.
# Owns: repository gates (invariants, self-tests, docs, private, dead-code) + all 4 SwiftPM test suites.
# Optional flags:
#   --self-test   Run fast gate negative-control self-tests and CLI fail-closed check (gates only)
#   --sim         Also generate & run iOS Simulator tests (Ballast, Gram, Tare)
#   -h, --help    Show usage
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF_TEST_ONLY=0
WITH_SIM=0

usage() {
    cat <<'EOF'
Usage: ./scripts/verify.sh [--self-test | --sim] [-h|--help]

Run all Ballast repository gates and SwiftPM test suites fail-closed:
  1. ./scripts/check-invariants.py --self-test
  2. ./scripts/check-invariants.py
  3. ./scripts/check-docs.sh
  4. ./scripts/check-private.sh
  5. ./scripts/check-dead-code.sh
  6. swift test in packages/BulkheadCore, packages/BulkheadUI,
     packages/BulkheadHealth, and tools/ballast-mcp

Options:
  --self-test   Run fast gate self-tests + CLI fail-closed check (gates only)
  --sim         Also run iOS Simulator tests via xcodegen + xcodebuild
                (override destination with SIM_DESTINATION)
  -h, --help    Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --self-test)
            SELF_TEST_ONLY=1
            shift
            ;;
        --sim)
            WITH_SIM=1
            shift
            ;;
        *)
            echo "verify: error: unknown argument '$1' (try --help)" >&2
            exit 2
            ;;
    esac
done

if [ "$SELF_TEST_ONLY" -eq 1 ] && [ "$WITH_SIM" -eq 1 ]; then
    echo "verify: error: --self-test and --sim are mutually exclusive" >&2
    exit 2
fi

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "verify: error: required command not found: $1" >&2
        exit 1
    }
}

STEP=0
TOTAL=0

run_step() {
    local label=$1
    shift
    STEP=$((STEP + 1))
    printf '\n==> [%d/%d] %s\n' "$STEP" "$TOTAL" "$label"
    if ! "$@"; then
        local rc=$?
        printf 'verify: FAILED [%d/%d] %s (exit %d)\n' "$STEP" "$TOTAL" "$label" "$rc" >&2
        exit "$rc"
    fi
}

cd "$ROOT"

if [ "$SELF_TEST_ONLY" -eq 1 ]; then
    require_cmd python3
    require_cmd bash
    TOTAL=5
    run_step "verify.sh rejects unknown flag (fail-closed)" bash -c '
        if "$1" --definitely-invalid-flag >/dev/null 2>&1; then
            echo "expected non-zero exit on unknown flag" >&2
            exit 1
        fi
        echo "unknown flag rejected fail-closed"
    ' _ "$0"
    run_step "check-invariants.py --self-test" ./scripts/check-invariants.py --self-test
    run_step "check-docs.sh --self-test" ./scripts/check-docs.sh --self-test
    run_step "check-private.sh --self-test" ./scripts/check-private.sh --self-test
    run_step "check-dead-code.sh --self-test" ./scripts/check-dead-code.sh --self-test
    printf '\nverify: PASS (%d/%d self-test checks)\n' "$STEP" "$TOTAL"
    exit 0
fi

require_cmd python3
require_cmd bash
require_cmd swift

PACKAGES=(
    "packages/BulkheadCore"
    "packages/BulkheadUI"
    "packages/BulkheadHealth"
    "tools/ballast-mcp"
)

TOTAL=$((5 + ${#PACKAGES[@]}))
if [ "$WITH_SIM" -eq 1 ]; then
    require_cmd xcodegen
    require_cmd xcodebuild
    TOTAL=$((TOTAL + 3))
fi

run_step "check-invariants.py --self-test" ./scripts/check-invariants.py --self-test
run_step "check-invariants.py" ./scripts/check-invariants.py
run_step "check-docs.sh" ./scripts/check-docs.sh
run_step "check-private.sh" ./scripts/check-private.sh
run_step "check-dead-code.sh" ./scripts/check-dead-code.sh

for pkg in "${PACKAGES[@]}"; do
    run_step "swift test ($pkg)" bash -c 'cd "$1" && swift test' _ "$ROOT/$pkg"
done

if [ "$WITH_SIM" -eq 1 ]; then
    SIM_DESTINATION="${SIM_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
    for entry in "apps/ballast:Ballast" "apps/gram:Gram" "apps/tare:Tare"; do
        app_dir="${entry%%:*}"
        scheme="${entry##*:}"
        run_step "simulator test ($scheme)" bash -c '
            set -euo pipefail
            cd "$1"
            xcodegen generate
            xcodebuild test -project "$2.xcodeproj" -scheme "$2" -destination "$3"
        ' _ "$ROOT/$app_dir" "$scheme" "$SIM_DESTINATION"
    done
fi

printf '\nverify: PASS (%d/%d checks)\n' "$STEP" "$TOTAL"
