#!/bin/zsh
# Responsibility: Build number assignment, .xcarchive creation, and compiled Info.plist / asset verification.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/lib.sh"
load_local_env

usage() {
  cat <<'EOF'
Usage: ./scripts/archive.sh --archive-path <path> [options]

Builds a Release .xcarchive and validates its compiled Info.plist and icon assets.

Options:
  --archive-path <path>             Output .xcarchive path (required)
  --platform <ios|maccatalyst>      Target platform (default: ios)
  --channel <dry-run|internal|external-prep>
                                    Channel used for deterministic build number (default: dry-run)
  --build-number <number>           Explicit CFBundleVersion override
  --marketing-version <version>     Explicit CFBundleShortVersionString override
  --sign-archive                    Sign during archive using APPLE_TEAM_ID (default for maccatalyst upload)
  -h, --help                        Show this help message
EOF
}

ARCHIVE_PATH=""
PLATFORM="ios"
CHANNEL="dry-run"
BUILD_NUMBER="${BUILD_NUMBER:-}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
SIGN_ARCHIVE="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --archive-path)
      ARCHIVE_PATH="${2:?Missing value for --archive-path}"
      shift 2
      ;;
    --platform)
      PLATFORM="${2:?Missing value for --platform}"
      shift 2
      ;;
    --channel)
      CHANNEL="${2:?Missing value for --channel}"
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
    --sign-archive)
      SIGN_ARCHIVE="true"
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

if [[ -z "${ARCHIVE_PATH}" ]]; then
  log_error "--archive-path is required."
  usage >&2
  exit 1
fi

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

case "${PLATFORM}" in
  ios)
    DESTINATION="generic/platform=iOS"
    APP_BUNDLE_REL="Products/Applications/Display.app"
    APP_PLIST_REL="${APP_BUNDLE_REL}/Info.plist"
    ASSETS_CAR_REL="${APP_BUNDLE_REL}/Assets.car"
    ;;
  maccatalyst)
    DESTINATION="generic/platform=macOS,variant=Mac Catalyst"
    APP_BUNDLE_REL="Products/Applications/Display.app"
    APP_PLIST_REL="${APP_BUNDLE_REL}/Contents/Info.plist"
    ASSETS_CAR_REL="${APP_BUNDLE_REL}/Contents/Resources/Assets.car"
    ;;
  *)
    log_error "Unsupported platform '${PLATFORM}' (expected ios or maccatalyst)."
    exit 1
    ;;
esac

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-archive.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

WORKSPACE_PATH="$(stage_swiftpm_workspace "${WORK_DIR}")"

build_extra_xcodebuild_flags
typeset -a EXTRA_FLAGS=("${REPLY_XCODEBUILD_FLAGS[@]}")

typeset -a BUILD_SETTINGS=(
  "CURRENT_PROJECT_VERSION=${BUILD_NUMBER}"
  "MARKETING_VERSION=${MARKETING_VERSION}"
)
if [[ -n "${OTHER_SWIFT_FLAGS_OVERRIDE:-}" ]]; then
  BUILD_SETTINGS+=("OTHER_SWIFT_FLAGS=${OTHER_SWIFT_FLAGS_OVERRIDE}")
fi

typeset -a SIGNING_ARGS=()
if [[ "${SIGN_ARCHIVE}" == "true" ]]; then
  if [[ -z "${APPLE_TEAM_ID:-}" ]]; then
    log_error "APPLE_TEAM_ID is required when --sign-archive is enabled."
    exit 1
  fi
  BUILD_SETTINGS+=(
    "DEVELOPMENT_TEAM=${APPLE_TEAM_ID}"
    "CODE_SIGN_STYLE=Automatic"
  )
  SIGNING_ARGS+=(-allowProvisioningUpdates)
  if [[ -n "${ASC_KEY_ID:-}" ]]; then
    if [[ -z "${ASC_ISSUER_ID:-}" ]]; then
      log_error "ASC_ISSUER_ID is required when ASC_KEY_ID is set."
      exit 1
    fi
    KEY_FILE="${ASC_KEY_PATH:-}"
    if [[ -z "${KEY_FILE}" ]]; then
      if [[ -z "${ASC_KEY_P8:-}" ]]; then
        log_error "Either ASC_KEY_PATH or ASC_KEY_P8 is required when ASC_KEY_ID is set."
        exit 1
      fi
      KEY_FILE="${WORK_DIR}/AuthKey_${ASC_KEY_ID}.p8"
      if [[ "${ASC_KEY_P8}" == *"BEGIN PRIVATE KEY"* ]]; then
        printf '%s\n' "${ASC_KEY_P8}" > "${KEY_FILE}"
      else
        printf '%s' "${ASC_KEY_P8}" | base64 -d > "${KEY_FILE}"
      fi
      chmod 600 "${KEY_FILE}"
    fi
    SIGNING_ARGS+=(
      -authenticationKeyPath "${KEY_FILE}"
      -authenticationKeyID "${ASC_KEY_ID}"
      -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
    )
  fi
else
  BUILD_SETTINGS+=("CODE_SIGNING_ALLOWED=NO")
fi

mkdir -p "${ARCHIVE_PATH:h}"
rm -rf "${ARCHIVE_PATH}"

log_info "Archiving Display (platform=${PLATFORM}, version=${MARKETING_VERSION}, build=${BUILD_NUMBER})..."
xcodebuild archive \
  -workspace "${WORKSPACE_PATH}" \
  -scheme Display \
  -destination "${DESTINATION}" \
  -archivePath "${ARCHIVE_PATH}" \
  "${SIGNING_ARGS[@]}" \
  "${EXTRA_FLAGS[@]}" \
  "${BUILD_SETTINGS[@]}"

APP_PLIST="${ARCHIVE_PATH}/${APP_PLIST_REL}"
ASSETS_CAR="${ARCHIVE_PATH}/${ASSETS_CAR_REL}"

python3 - "${APP_PLIST}" "${ASSETS_CAR}" "${EXPECTED_BUNDLE_ID}" "${MARKETING_VERSION}" "${BUILD_NUMBER}" <<'PY'
import os
import plistlib
import sys

plist_path, assets_car, expected_bundle_id, expected_marketing, expected_build = sys.argv[1:6]
if not os.path.isfile(plist_path):
    sys.exit(f"Error: Compiled Info.plist missing at {plist_path}")
if not os.path.isfile(assets_car):
    sys.exit(f"Error: Compiled Assets.car (AppIcon) missing at {assets_car}")

with open(plist_path, "rb") as f:
    plist = plistlib.load(f)

actual_bundle_id = plist.get("CFBundleIdentifier")
actual_marketing = plist.get("CFBundleShortVersionString")
actual_build = plist.get("CFBundleVersion")
non_exempt = plist.get("ITSAppUsesNonExemptEncryption")

if actual_bundle_id != expected_bundle_id:
    sys.exit(f"Error: CFBundleIdentifier mismatch ({actual_bundle_id!r} != {expected_bundle_id!r})")
if actual_marketing != expected_marketing:
    sys.exit(f"Error: CFBundleShortVersionString mismatch ({actual_marketing!r} != {expected_marketing!r})")
if actual_build != expected_build:
    sys.exit(f"Error: CFBundleVersion mismatch ({actual_build!r} != {expected_build!r})")
if non_exempt is not False:
    sys.exit(f"Error: ITSAppUsesNonExemptEncryption must be False, got {non_exempt!r}")
PY

log_info "Verified archive at ${ARCHIVE_PATH}: ${EXPECTED_BUNDLE_ID} ${MARKETING_VERSION} (${BUILD_NUMBER})"
