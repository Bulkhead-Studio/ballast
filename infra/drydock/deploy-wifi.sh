#!/usr/bin/env bash
# Drydock — Reusable Wi-Fi build, install, and launch script for Bulkhead Studio iOS apps.
# INVARIANT: Never hardcode Team IDs, device UDIDs, or ASC credentials; resolve Config/LocalSigning.xcconfig
# (including from the primary git worktree), refuse accidental fallback bundle IDs or duplicate-name installs
# on physical devices, and clean up ephemeral files on exit.
set -euo pipefail

usage() {
  cat <<'EOF' >&2
Usage: deploy-wifi.sh <app-dir> <scheme> [bundle-id] [options]

Options:
  --release              Build optimized Release (-O WMO) signed with Apple Development for daily-driver Wi-Fi installs
  --console              Attach console logs on launch
  --allow-dev-bundle-id  Allow installing fallback studio.bulkhead.dev.* / com.example.* bundle IDs
  --replace-duplicate    Uninstall conflicting developer-built duplicate(s) with the same app name before installing
  -h, --help             Show this help message

If [bundle-id] is omitted, CFBundleIdentifier is read directly from the built .app/Info.plist.
EOF
}

POSITIONAL=()
BUILD_CONFIG="Debug"
CONSOLE_FLAG=0
ALLOW_DEV_BUNDLE_ID=0
REPLACE_DUPLICATE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --release)
      BUILD_CONFIG="Release"
      shift
      ;;
    --console)
      CONSOLE_FLAG=1
      shift
      ;;
    --allow-dev-bundle-id)
      ALLOW_DEV_BUNDLE_ID=1
      shift
      ;;
    --replace-duplicate)
      REPLACE_DUPLICATE=1
      shift
      ;;
    --*)
      echo "drydock: unknown option '$1'" >&2
      usage
      exit 2
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

if [[ ${#POSITIONAL[@]} -lt 2 || ${#POSITIONAL[@]} -gt 3 ]]; then
  usage
  exit 2
fi

APP_DIR="${POSITIONAL[0]}"
SCHEME="${POSITIONAL[1]}"
EXPECTED_BUNDLE_ID="${POSITIONAL[2]:-}"

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ ! -d "$REPO_ROOT/$APP_DIR" ]]; then
  echo "drydock: app directory not found: $APP_DIR" >&2
  exit 2
fi

LOCAL_SIGNING="$REPO_ROOT/Config/LocalSigning.xcconfig"
USING_SHARED_WORKTREE_SIGNING=0
if [[ ! -f "$LOCAL_SIGNING" ]]; then
  GIT_COMMON_DIR="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [[ -n "$GIT_COMMON_DIR" && -f "$GIT_COMMON_DIR/../Config/LocalSigning.xcconfig" ]]; then
    LOCAL_SIGNING="$(cd "$GIT_COMMON_DIR/.." && pwd)/Config/LocalSigning.xcconfig"
    USING_SHARED_WORKTREE_SIGNING=1
  fi
fi

if [[ "$USING_SHARED_WORKTREE_SIGNING" -eq 1 ]]; then
  echo "drydock: using Config/LocalSigning.xcconfig from primary git worktree" >&2
fi

if [[ ! -f "$LOCAL_SIGNING" && "$ALLOW_DEV_BUNDLE_ID" -eq 0 ]]; then
  echo "drydock: missing Config/LocalSigning.xcconfig (cannot deploy without a canonical bundle prefix)." >&2
  echo "Copy Config/LocalSigning.xcconfig.example -> Config/LocalSigning.xcconfig, or pass --allow-dev-bundle-id." >&2
  exit 1
fi

read_xcconfig_val() {
  local key="$1"
  [[ -f "$LOCAL_SIGNING" ]] || return 0
  awk -F= -v k="$key" '
    $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      val = substr($0, index($0, "=") + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      print val
    }
  ' "$LOCAL_SIGNING" | tail -n1
}

ASC_KEY_PATH="${ASC_KEY_PATH:-$(read_xcconfig_val ASC_KEY_PATH)}"
ASC_KEY_ID="${ASC_KEY_ID:-$(read_xcconfig_val ASC_KEY_ID)}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-$(read_xcconfig_val ASC_ISSUER_ID)}"
ASC_OP_VAULT="${ASC_OP_VAULT:-$(read_xcconfig_val ASC_OP_VAULT)}"
ASC_OP_ITEM="${ASC_OP_ITEM:-$(read_xcconfig_val ASC_OP_ITEM)}"
ASC_OP_TOKEN_FILE="${ASC_OP_TOKEN_FILE:-$(read_xcconfig_val ASC_OP_TOKEN_FILE)}"
ASC_OP_TOKEN_FILE="${ASC_OP_TOKEN_FILE/#\~/$HOME}"

DRYDOCK_TMP_DIR="$(mktemp -d)"
chmod 700 "$DRYDOCK_TMP_DIR"
cleanup() {
  if [[ -n "${DRYDOCK_TMP_DIR:-}" && -d "$DRYDOCK_TMP_DIR" ]]; then
    rm -rf "$DRYDOCK_TMP_DIR"
  fi
}
trap cleanup EXIT

XCODEBUILD_EXTRA_ARGS=()
if [[ -f "$LOCAL_SIGNING" ]]; then
  XCODEBUILD_EXTRA_ARGS+=(-xcconfig "$LOCAL_SIGNING")
fi

if [[ -z "$ASC_KEY_PATH" && -n "$ASC_OP_VAULT" && -n "$ASC_OP_ITEM" ]]; then
  if command -v op >/dev/null 2>&1; then
    DRYDOCK_OP_TOKEN=""
    if [[ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]]; then
      OP_TOKEN_SOURCE=""
      if [[ -n "$ASC_OP_TOKEN_FILE" ]]; then
        if [[ ! -f "$ASC_OP_TOKEN_FILE" ]]; then
          echo "drydock: ASC_OP_TOKEN_FILE not found: $ASC_OP_TOKEN_FILE" >&2
          exit 1
        fi
        OP_TOKEN_SOURCE="$ASC_OP_TOKEN_FILE"
      elif [[ -f "$HOME/.config/drydock/op-service-account-token" ]]; then
        OP_TOKEN_SOURCE="$HOME/.config/drydock/op-service-account-token"
      fi
      if [[ -n "$OP_TOKEN_SOURCE" ]]; then
        if ! python3 -c 'import os, stat, sys; st = os.stat(sys.argv[1]); sys.exit(0 if stat.S_ISREG(st.st_mode) and (st.st_mode & 0o077) == 0 else 1)' "$OP_TOKEN_SOURCE"; then
          echo "drydock: refusing to read 1Password service account token with loose permissions: $OP_TOKEN_SOURCE (run: chmod 600 \"$OP_TOKEN_SOURCE\")" >&2
          exit 1
        fi
        DRYDOCK_OP_TOKEN="$(tr -d '\r\n' < "$OP_TOKEN_SOURCE")"
        if [[ -z "$DRYDOCK_OP_TOKEN" ]]; then
          echo "drydock: 1Password service account token file is empty: $OP_TOKEN_SOURCE" >&2
          exit 1
        fi
      fi
    fi

    run_op() {
      if [[ -n "$DRYDOCK_OP_TOKEN" ]]; then
        OP_SERVICE_ACCOUNT_TOKEN="$DRYDOCK_OP_TOKEN" op "$@"
      else
        op "$@"
      fi
    }

    run_op item get "$ASC_OP_ITEM" --vault "$ASC_OP_VAULT" --format json > "$DRYDOCK_TMP_DIR/item.json"
    read -r OP_REF PARSED_KEY_ID PARSED_ISSUER_ID < <(python3 - "$DRYDOCK_TMP_DIR/item.json" <<'PY'
import json, re, sys
d = json.load(open(sys.argv[1]))
fields = {
    (f.get("label") or "").strip().lower().replace("_", "-").replace(" ", "-"): (f.get("value") or "").strip()
    for f in d.get("fields", [])
    if f.get("value")
}
p8 = next((f for f in d.get("files", []) if (f.get("name") or "").endswith(".p8")), None)
if not p8:
    raise SystemExit("drydock: 1Password ASC item has no .p8 attachment")
ref = "op://{}/{}/{}".format(d["vault"]["id"], d["id"], p8["id"])
key_id = fields.get("key-id", "")
if not key_id:
    m = re.match(r"^AuthKey_([A-Z0-9]+)\.p8$", p8["name"])
    if m:
        key_id = m.group(1)
issuer_id = fields.get("issuer-id", "")
print(ref, key_id, issuer_id)
PY
)
    if [[ -n "$OP_REF" && -n "$PARSED_KEY_ID" && -n "$PARSED_ISSUER_ID" ]]; then
      ASC_KEY_PATH="$DRYDOCK_TMP_DIR/AuthKey_${PARSED_KEY_ID}.p8"
      run_op read "$OP_REF" --out-file "$ASC_KEY_PATH" --force >/dev/null
      chmod 600 "$ASC_KEY_PATH"
      ASC_KEY_ID="${ASC_KEY_ID:-$PARSED_KEY_ID}"
      ASC_ISSUER_ID="${ASC_ISSUER_ID:-$PARSED_ISSUER_ID}"
    fi
    unset DRYDOCK_OP_TOKEN
    rm -f "$DRYDOCK_TMP_DIR/item.json"
  fi
fi

if [[ -n "$ASC_KEY_PATH" && -n "$ASC_KEY_ID" && -n "$ASC_ISSUER_ID" ]]; then
  XCODEBUILD_EXTRA_ARGS+=(
    -authenticationKeyPath "$ASC_KEY_PATH"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  )
fi

if [[ "$BUILD_CONFIG" == "Release" ]]; then
  XCODEBUILD_EXTRA_ARGS+=(CODE_SIGN_IDENTITY="Apple Development")
fi

use_satellites() {
  [[ "${SATELLITES_DISABLE:-0}" != "1" ]] && command -v satellites >/dev/null 2>&1
}

run_heavy_xcodebuild() {
  if use_satellites; then
    satellites heavy-slot -- satellites capped-run --time "${DRYDOCK_BUILD_TIMEOUT:-3600}" -- xcodebuild "$@"
  else
    xcodebuild "$@"
  fi
}

cd "$REPO_ROOT/$APP_DIR"

DERIVED_DATA_PATH=".build/ios"
if use_satellites; then
  DERIVED_DATA_PATH="$(satellites build-folder)"
fi

xcodegen generate
run_heavy_xcodebuild -scheme "$SCHEME" -configuration "$BUILD_CONFIG" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -allowProvisioningUpdates \
  ${XCODEBUILD_EXTRA_ARGS[@]+"${XCODEBUILD_EXTRA_ARGS[@]}"} \
  build

APP_BUNDLE="$DERIVED_DATA_PATH/Build/Products/${BUILD_CONFIG}-iphoneos/${SCHEME}.app"
INFO_PLIST="$APP_BUNDLE/Info.plist"
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "drydock: built app bundle missing Info.plist: $INFO_PLIST" >&2
  exit 1
fi

IFS=$'\t' read -r BUILT_BUNDLE_ID DISPLAY_NAME < <(python3 - "$INFO_PLIST" "$SCHEME" <<'PY'
import pathlib, plistlib, sys
p = plistlib.loads(pathlib.Path(sys.argv[1]).read_bytes())
bid = str(p.get("CFBundleIdentifier") or "").strip()
name = str(p.get("CFBundleDisplayName") or p.get("CFBundleName") or sys.argv[2]).strip()
if not bid:
    raise SystemExit("drydock: built Info.plist has no CFBundleIdentifier")
print(f"{bid}\t{name}")
PY
)

if [[ "$ALLOW_DEV_BUNDLE_ID" -eq 0 ]] && [[ "$BUILT_BUNDLE_ID" == studio.bulkhead.dev.* || "$BUILT_BUNDLE_ID" == com.example.* ]]; then
  echo "drydock: refusing to install fallback bundle ID '$BUILT_BUNDLE_ID' onto a physical iPhone." >&2
  echo "Set BULKHEAD_BUNDLE_ID_PREFIX in Config/LocalSigning.xcconfig so installs update your canonical app in place (or pass --allow-dev-bundle-id)." >&2
  exit 1
fi

if [[ -n "$EXPECTED_BUNDLE_ID" && "$EXPECTED_BUNDLE_ID" != "$BUILT_BUNDLE_ID" ]]; then
  echo "drydock: bundle ID mismatch — requested '$EXPECTED_BUNDLE_ID', built '$BUILT_BUNDLE_ID'." >&2
  echo "Omit [bundle-id] to use the built Info.plist directly, or fix Config/LocalSigning.xcconfig." >&2
  exit 1
fi

DEV=$(xcrun devicectl list devices \
  --filter "properties.hardware.reality == 'physical' AND properties.hardware.deviceType == 'iPhone'" \
  --columns "CoreDevice ID" --hide-default-columns --hide-headers | head -n1 | xargs)

if [[ -z "$DEV" ]]; then
  echo "drydock: no physical iPhone discovered via devicectl" >&2
  exit 1
fi

APPS_JSON="$DRYDOCK_TMP_DIR/apps.json"
xcrun devicectl device info apps --device "$DEV" --json-output "$APPS_JSON" >/dev/null

CONFLICTS_FILE="$DRYDOCK_TMP_DIR/conflicts.txt"
python3 - "$APPS_JSON" "$BUILT_BUNDLE_ID" "$DISPLAY_NAME" "$REPLACE_DUPLICATE" "$CONFLICTS_FILE" <<'PY'
import json, pathlib, sys

apps_json, built_bid, display_name, replace_flag, conflicts_out = sys.argv[1:6]
replace_duplicate = replace_flag == "1"
data = json.loads(pathlib.Path(apps_json).read_text(encoding="utf-8"))
apps = data.get("result", {}).get("apps", [])

visible = [
    a for a in apps
    if not a.get("hidden") and not a.get("internalApp") and not a.get("appClip")
]
same_id = [a for a in visible if a.get("bundleIdentifier") == built_bid]
vessel_suffix = "." + built_bid.rsplit(".", 1)[-1].lower() if "." in built_bid else ""

conflicts = []
for a in visible:
    bid = str(a.get("bundleIdentifier") or "")
    if not bid or bid == built_bid:
        continue
    name = str(a.get("name") or "").strip()
    same_name = bool(display_name) and name.casefold() == display_name.casefold()
    same_dev_fallback = (
        bool(vessel_suffix)
        and (a.get("builtByDeveloper") is True)
        and bid.lower().startswith(("studio.bulkhead.dev.", "com.example."))
        and bid.lower().endswith(vessel_suffix)
    )
    if same_name or same_dev_fallback:
        conflicts.append(a)

if conflicts:
    if not replace_duplicate:
        print(
            f"drydock: duplicate app guard blocked install of '{display_name}' ({built_bid}) — "
            "conflicting app(s) already installed on iPhone:",
            file=sys.stderr,
        )
        for c in conflicts:
            print(
                f"  - {c.get('name')} ({c.get('bundleIdentifier')}) "
                f"v{c.get('version', '?')} ({c.get('bundleVersion', '?')}) "
                f"builtByDeveloper={c.get('builtByDeveloper')}",
                file=sys.stderr,
            )
        print(
            "Re-run with --replace-duplicate to uninstall the stale developer copy first, "
            "or check Config/LocalSigning.xcconfig if your bundle prefix drifted.",
            file=sys.stderr,
        )
        sys.exit(1)

    unsafe = [
        c for c in conflicts
        if not c.get("removable")
        or not (
            c.get("builtByDeveloper") is True
            or str(c.get("bundleIdentifier") or "").lower().startswith(("studio.bulkhead.dev.", "com.example."))
        )
    ]
    if unsafe:
        print(
            "drydock: refusing to auto-uninstall non-developer or non-removable conflicting app(s):",
            file=sys.stderr,
        )
        for c in unsafe:
            print(f"  - {c.get('name')} ({c.get('bundleIdentifier')})", file=sys.stderr)
        sys.exit(1)

    pathlib.Path(conflicts_out).write_text(
        "\n".join(str(c["bundleIdentifier"]) for c in conflicts) + "\n",
        encoding="utf-8",
    )
    sys.exit(0)

if same_id:
    cur = same_id[0]
    print(
        f"drydock: upgrading existing {display_name} ({built_bid}) in place "
        f"[installed v{cur.get('version', '?')} ({cur.get('bundleVersion', '?')})]",
        file=sys.stderr,
    )
else:
    print(f"drydock: installing {display_name} ({built_bid})", file=sys.stderr)
PY

if [[ -s "$CONFLICTS_FILE" ]]; then
  while IFS= read -r conflict_bid; do
    [[ -n "$conflict_bid" ]] || continue
    echo "drydock: uninstalling duplicate developer app '$conflict_bid'" >&2
    xcrun devicectl device uninstall app --device "$DEV" "$conflict_bid"
  done < "$CONFLICTS_FILE"
fi

xcrun devicectl device install app --device "$DEV" "$APP_BUNDLE"
if [[ "$CONSOLE_FLAG" -eq 1 ]]; then
  xcrun devicectl device process launch --device "$DEV" --terminate-existing --console "$BUILT_BUNDLE_ID"
else
  xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUILT_BUNDLE_ID"
fi
