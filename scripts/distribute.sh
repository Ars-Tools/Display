#!/bin/zsh
# Responsibility: Branch guard, strict credential verification, duplicate upload prevention,
# Cloud-Managed signing, and App Store Connect / TestFlight upload.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/lib.sh"
load_local_env

usage() {
  cat <<'EOF'
Usage:
  ./scripts/distribute.sh --channel <internal|external-prep> --archive-path <path> [options]
  ./scripts/distribute.sh --channel <internal|external-prep> --preflight-only [options]

Enforces release branch policy, strictly validates signing/upload credentials, guards against
duplicate build numbers, signs the archive, and uploads it to TestFlight.

Options:
  --channel <internal|external-prep>  Distribution channel (required)
                                        internal:      testFlightInternalTestingOnly = true
                                        external-prep: testFlightInternalTestingOnly = false
  --archive-path <path>               Path to .xcarchive produced by archive.sh
  --preflight-only                    Validate branch, credentials, and duplicate build state without uploading
  --platform <ios|maccatalyst>        Platform (default: ios; auto-detected when --archive-path is provided)
  --build-number <number>             Expected build number (used with --preflight-only)
  --marketing-version <version>       Expected marketing version (used with --preflight-only)
  --skip-if-exists                    Exit 0 cleanly instead of failing if this exact build was already uploaded
  --allow-non-release-branch          Local-only override for branch guard (rejected in CI)
  -h, --help                          Show this help message
EOF
}

CHANNEL=""
ARCHIVE_PATH=""
PREFLIGHT_ONLY="false"
PLATFORM="ios"
BUILD_NUMBER="${BUILD_NUMBER:-}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
SKIP_IF_EXISTS="false"
ALLOW_NON_RELEASE_BRANCH="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      CHANNEL="${2:?Missing value for --channel}"
      shift 2
      ;;
    --archive-path)
      ARCHIVE_PATH="${2:?Missing value for --archive-path}"
      shift 2
      ;;
    --preflight-only)
      PREFLIGHT_ONLY="true"
      shift
      ;;
    --platform)
      PLATFORM="${2:?Missing value for --platform}"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER="${2:?Missing value for --build-number}"
      shift 2
      ;;
    --marketing-version)
      MARKETING_VERSION="${2:?Missing value for --marketing-version}"
      shift 2
      ;;
    --skip-if-exists)
      SKIP_IF_EXISTS="true"
      shift
      ;;
    --allow-non-release-branch)
      ALLOW_NON_RELEASE_BRANCH="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      log_error "Unknown option: $1"
      usage >&2
      exit 1
      ;;
  esac
done

case "${CHANNEL}" in
  internal|external-prep)
    ;;
  "")
    log_error "--channel <internal|external-prep> is required."
    usage >&2
    exit 1
    ;;
  *)
    log_error "Invalid --channel '${CHANNEL}' (expected internal or external-prep)."
    exit 1
    ;;
esac

if [[ "${PREFLIGHT_ONLY}" != "true" && -z "${ARCHIVE_PATH}" ]]; then
  log_error "--archive-path is required unless --preflight-only is set."
  exit 1
fi

# 1. Enforce branch policy: TestFlight distribution is strictly prohibited on develop / non-release branches.
CURRENT_BRANCH="$(resolve_git_branch)"
if [[ "${ALLOW_NON_RELEASE_BRANCH}" == "true" && "${CI:-}" == "true" ]]; then
  log_error "--allow-non-release-branch cannot be used in CI."
  exit 1
fi

if [[ "${ALLOW_NON_RELEASE_BRANCH}" != "true" ]]; then
  if ! is_commit_on_release_branch; then
    log_error "TestFlight distribution is restricted to the 'release' branch (current branch: '${CURRENT_BRANCH:-detached}')."
    exit 1
  fi
fi

# 2. Strictly validate credentials: missing or malformed credentials MUST fail (never treated as success).
if [[ -z "${APPLE_TEAM_ID:-}" || ! "${APPLE_TEAM_ID}" =~ ^[A-Z0-9]{10}$ ]]; then
  log_error "Valid 10-character APPLE_TEAM_ID is required for TestFlight distribution."
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-distribute.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

KEY_FILE=""
typeset -a AUTH_FLAGS=()

if [[ "${CI:-}" == "true" || -n "${ASC_KEY_ID:-}" || -n "${ASC_ISSUER_ID:-}" || -n "${ASC_KEY_PATH:-}" || -n "${ASC_KEY_P8:-}" ]]; then
  if [[ -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" ]]; then
    log_error "Both ASC_KEY_ID and ASC_ISSUER_ID are required for App Store Connect API authentication."
    exit 1
  fi
  if [[ -n "${ASC_KEY_PATH:-}" ]]; then
    if [[ ! -f "${ASC_KEY_PATH}" ]]; then
      log_error "ASC_KEY_PATH does not exist: ${ASC_KEY_PATH}"
      exit 1
    fi
    KEY_FILE="${ASC_KEY_PATH}"
  elif [[ -n "${ASC_KEY_P8:-}" ]]; then
    KEY_FILE="${WORK_DIR}/AuthKey_${ASC_KEY_ID}.p8"
    if [[ "${ASC_KEY_P8}" == *"BEGIN PRIVATE KEY"* ]]; then
      printf '%s\n' "${ASC_KEY_P8}" > "${KEY_FILE}"
    else
      if ! printf '%s' "${ASC_KEY_P8}" | base64 -d > "${KEY_FILE}" 2>/dev/null; then
        log_error "ASC_KEY_P8 is neither valid PEM nor valid base64."
        exit 1
      fi
    fi
    chmod 600 "${KEY_FILE}"
  else
    log_error "Either ASC_KEY_PATH or ASC_KEY_P8 is required for App Store Connect API authentication."
    exit 1
  fi

  if ! openssl pkey -in "${KEY_FILE}" -noout >/dev/null 2>&1; then
    log_error "The provided App Store Connect .p8 private key is invalid or unreadable."
    exit 1
  fi

  AUTH_FLAGS=(
    -authenticationKeyPath "${KEY_FILE}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
else
  # Local execution without API key: verify that Xcode has a signed-in Apple Developer account.
  if ! defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists >/dev/null 2>&1 &&
     ! defaults read com.apple.dt.Xcode IDEProvisioningTeams >/dev/null 2>&1; then
    log_error "No App Store Connect API key provided and no signed-in Xcode account detected."
    exit 1
  fi
fi

# 3. Resolve version, build number, and platform metadata.
if [[ -n "${ARCHIVE_PATH}" ]]; then
  if [[ ! -d "${ARCHIVE_PATH}" ]]; then
    log_error "Archive not found at ${ARCHIVE_PATH}"
    exit 1
  fi
  if [[ -f "${ARCHIVE_PATH}/Products/Applications/Display.app/Contents/Info.plist" ]]; then
    PLATFORM="maccatalyst"
    APP_PLIST="${ARCHIVE_PATH}/Products/Applications/Display.app/Contents/Info.plist"
  elif [[ -f "${ARCHIVE_PATH}/Products/Applications/Display.app/Info.plist" ]]; then
    PLATFORM="ios"
    APP_PLIST="${ARCHIVE_PATH}/Products/Applications/Display.app/Info.plist"
  else
    log_error "Could not locate Display.app Info.plist inside ${ARCHIVE_PATH}"
    exit 1
  fi
  MARKETING_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_PLIST}")"
  BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${APP_PLIST}")"
else
  if [[ -z "${BUILD_NUMBER}" ]]; then
    BUILD_NUMBER="$(compute_build_number "${CHANNEL}")"
  else
    validate_build_number "${BUILD_NUMBER}"
  fi
  if [[ -z "${MARKETING_VERSION}" ]]; then
    MARKETING_VERSION="$(extract_default_marketing_version)"
  else
    MARKETING_VERSION="$(normalize_marketing_version "${MARKETING_VERSION}")"
  fi
fi

ASC_PLATFORM="IOS"
if [[ "${PLATFORM}" == "maccatalyst" ]]; then
  ASC_PLATFORM="MAC_OS"
fi

# 4. Duplicate upload check: local ledger + App Store Connect API preflight (when API key is configured).
LEDGER_FILE="${REPO_ROOT}/.build/upload-ledger.tsv"
if [[ -f "${LEDGER_FILE}" ]]; then
  if awk -F'\t' -v p="${PLATFORM}" -v mv="${MARKETING_VERSION}" -v bn="${BUILD_NUMBER}" \
      '$1 == p && $2 == mv && $3 == bn { found = 1 } END { exit(found ? 0 : 1) }' "${LEDGER_FILE}"; then
    if [[ "${SKIP_IF_EXISTS}" == "true" ]]; then
      log_info "Build ${MARKETING_VERSION} (${BUILD_NUMBER}) for ${PLATFORM} is already recorded in local ledger; skipping duplicate upload."
      exit 0
    fi
    log_error "Duplicate upload prevented: ${PLATFORM} ${MARKETING_VERSION} (${BUILD_NUMBER}) was already uploaded from this workspace."
    exit 1
  fi
fi

if [[ -n "${KEY_FILE}" && "${SKIP_ASC_API_PREFLIGHT:-false}" != "true" ]]; then
  log_info "Checking App Store Connect for existing build ${MARKETING_VERSION} (${BUILD_NUMBER}) [${ASC_PLATFORM}]..."
  set +e
  python3 - "${ASC_KEY_ID}" "${ASC_ISSUER_ID}" "${KEY_FILE}" "${EXPECTED_BUNDLE_ID}" "${ASC_PLATFORM}" "${MARKETING_VERSION}" "${BUILD_NUMBER}" <<'PY'
import base64
import json
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

key_id, issuer_id, key_file, bundle_id, asc_platform, marketing_ver, build_num = sys.argv[1:8]

def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

now = int(time.time())
header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
payload = b64url(json.dumps({
    "iss": issuer_id,
    "iat": now,
    "exp": now + 300,
    "aud": "appstoreconnect-v1",
}, separators=(",", ":")).encode())
signing_input = f"{header}.{payload}".encode("ascii")

der = subprocess.check_output(["/usr/bin/openssl", "dgst", "-sha256", "-sign", key_file], input=signing_input)
idx = 2 + (der[1] - 0x80 if der[1] & 0x80 else 0)
rlen = der[idx + 1]
r = der[idx + 2 : idx + 2 + rlen].lstrip(b"\x00").rjust(32, b"\x00")
idx += 2 + rlen
slen = der[idx + 1]
s = der[idx + 2 : idx + 2 + slen].lstrip(b"\x00").rjust(32, b"\x00")
token = f"{header}.{payload}.{b64url(r + s)}"

def asc_get(url: str) -> dict:
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        print(f"Error: App Store Connect API returned HTTP {e.code}: {body}", file=sys.stderr)
        sys.exit(1)
    except Exception as e:
        print(f"Error: Failed to reach App Store Connect API: {e}", file=sys.stderr)
        sys.exit(1)

apps_url = "https://api.appstoreconnect.apple.com/v1/apps?" + urllib.parse.urlencode({
    "filter[bundleId]": bundle_id,
    "limit": "1",
})
apps = asc_get(apps_url).get("data", [])
if not apps:
    print(f"Error: App record for bundleId '{bundle_id}' does not exist in App Store Connect.", file=sys.stderr)
    sys.exit(1)

app_id = apps[0]["id"]
builds_url = "https://api.appstoreconnect.apple.com/v1/builds?" + urllib.parse.urlencode({
    "filter[app]": app_id,
    "filter[version]": build_num,
    "include": "preReleaseVersion",
    "limit": "20",
})
builds_resp = asc_get(builds_url)
pre_by_id = {
    item["id"]: item.get("attributes", {})
    for item in builds_resp.get("included", [])
    if item.get("type") == "preReleaseVersions"
}
for b in builds_resp.get("data", []):
    rel = b.get("relationships", {}).get("preReleaseVersion", {}).get("data")
    if not rel:
        sys.exit(10)
    attrs = pre_by_id.get(rel.get("id"), {})
    if attrs.get("platform") == asc_platform and attrs.get("version") == marketing_ver:
        sys.exit(10)
sys.exit(0)
PY
  asc_status=$?
  set -e
  if [[ ${asc_status} -eq 10 ]]; then
    if [[ "${SKIP_IF_EXISTS}" == "true" ]]; then
      log_info "Build ${MARKETING_VERSION} (${BUILD_NUMBER}) [${ASC_PLATFORM}] already exists on App Store Connect; skipping duplicate upload."
      exit 0
    fi
    log_error "Duplicate upload prevented: Build ${MARKETING_VERSION} (${BUILD_NUMBER}) [${ASC_PLATFORM}] already exists on App Store Connect."
    exit 1
  elif [[ ${asc_status} -ne 0 ]]; then
    exit "${asc_status}"
  fi
fi

if [[ "${PREFLIGHT_ONLY}" == "true" ]]; then
  log_info "Distribution preflight passed (channel=${CHANNEL}, platform=${PLATFORM}, version=${MARKETING_VERSION}, build=${BUILD_NUMBER})."
  exit 0
fi

INTERNAL_ONLY_XML="<true/>"
if [[ "${CHANNEL}" == "external-prep" ]]; then
  INTERNAL_ONLY_XML="<false/>"
fi

EXPORT_PLIST="${WORK_DIR}/ExportOptions.plist"
EXPORT_DIR="${WORK_DIR}/Export"

cat <<EOF > "${EXPORT_PLIST}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${APPLE_TEAM_ID}</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
	<key>testFlightInternalTestingOnly</key>
	${INTERNAL_ONLY_XML}
</dict>
</plist>
EOF

log_info "Signing and uploading ${ARCHIVE_PATH} to App Store Connect (channel=${CHANNEL})..."
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportOptionsPlist "${EXPORT_PLIST}" \
  -exportPath "${EXPORT_DIR}" \
  -allowProvisioningUpdates \
  "${AUTH_FLAGS[@]}"

mkdir -p "${LEDGER_FILE:h}"
COMMIT_SHA="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  "${PLATFORM}" "${MARKETING_VERSION}" "${BUILD_NUMBER}" "${CHANNEL}" "${COMMIT_SHA}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  >> "${LEDGER_FILE}"

log_info "Successfully uploaded Display ${MARKETING_VERSION} (${BUILD_NUMBER}) [${PLATFORM}, channel=${CHANNEL}] to TestFlight."
