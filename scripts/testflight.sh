#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./scripts/testflight.sh [options]

Automates building, archiving, signing, and uploading Display.swiftpm to TestFlight.

Options:
  --platform <ios|maccatalyst|all>  Target platform (default: ios)
  --build-number <number>           Explicit CFBundleVersion (default: UTC YYYYMMDDHHMMSS)
  --marketing-version <version>     Override CFBundleShortVersionString
  --internal-only                   Restrict build to TestFlight internal testers only
  --dry-run                         Build unsigned archive and verify Info.plist without uploading
  -h, --help                        Show this help message

Environment variables (may also be placed in .env.local):
  APPLE_TEAM_ID   10-character Apple Developer Team ID (required unless --dry-run)
  ASC_KEY_ID      App Store Connect API Key ID (optional locally if Xcode is signed in; required in CI)
  ASC_ISSUER_ID   App Store Connect API Issuer ID (required when ASC_KEY_ID is set)
  ASC_KEY_PATH    Path to AuthKey_<KEY_ID>.p8 file (or provide ASC_KEY_P8)
  ASC_KEY_P8      Raw PEM or base64-encoded contents of AuthKey_<KEY_ID>.p8
  SIGN_ARCHIVE    yes|no|auto (default: auto; uses unsigned archive + cloud export signing on iOS)
EOF
}

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

if [[ -f "${REPO_ROOT}/.env.local" ]]; then
  set -a
  source "${REPO_ROOT}/.env.local"
  set +a
fi

PLATFORM="${PLATFORM:-ios}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M%S)}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
INTERNAL_ONLY="${INTERNAL_ONLY:-false}"
DRY_RUN="false"
SIGN_ARCHIVE="${SIGN_ARCHIVE:-auto}"

while [[ $# -gt 0 ]]; do
  case "$1" in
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
    --internal-only)
      INTERNAL_ONLY="true"
      shift
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "${BUILD_NUMBER}" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "Error: BUILD_NUMBER (${BUILD_NUMBER}) must contain 1-3 dot-separated integers." >&2
  exit 1
fi

if [[ "${DRY_RUN}" != "true" && -z "${APPLE_TEAM_ID:-}" ]]; then
  echo "Error: APPLE_TEAM_ID is required (set env var or add APPLE_TEAM_ID=... to .env.local)." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-testflight.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

# xcodebuild requires a real directory (not a symlink) whose name ends with .swiftpm
if [[ "${REPO_ROOT:t}" == *.swiftpm ]]; then
  WORKSPACE_PATH="${REPO_ROOT}"
else
  WORKSPACE_PATH="${WORK_DIR}/Display.swiftpm"
  mkdir -p "${WORKSPACE_PATH}"
  rsync -a \
    --exclude='.git' \
    --exclude='.build' \
    --exclude='build' \
    --exclude='DerivedData' \
    --exclude='*.xcarchive' \
    --exclude='.env.local' \
    --exclude='*.p8' \
    "${REPO_ROOT}/" "${WORKSPACE_PATH}/"
fi

typeset -a AUTH_FLAGS=()
if [[ "${DRY_RUN}" != "true" && -n "${ASC_KEY_ID:-}" ]]; then
  if [[ -z "${ASC_ISSUER_ID:-}" ]]; then
    echo "Error: ASC_ISSUER_ID is required when ASC_KEY_ID is set." >&2
    exit 1
  fi
  KEY_FILE="${ASC_KEY_PATH:-}"
  if [[ -z "${KEY_FILE}" ]]; then
    if [[ -z "${ASC_KEY_P8:-}" ]]; then
      echo "Error: Either ASC_KEY_PATH or ASC_KEY_P8 must be provided when ASC_KEY_ID is set." >&2
      exit 1
    fi
    KEY_FILE="${WORK_DIR}/AuthKey_${ASC_KEY_ID}.p8"
    if [[ "${ASC_KEY_P8}" == *"BEGIN PRIVATE KEY"* ]]; then
      printf '%s\n' "${ASC_KEY_P8}" > "${KEY_FILE}"
    else
      printf '%s' "${ASC_KEY_P8}" | base64 -d > "${KEY_FILE}"
    fi
    chmod 600 "${KEY_FILE}"
  elif [[ ! -f "${KEY_FILE}" ]]; then
    echo "Error: ASC_KEY_PATH does not exist: ${KEY_FILE}" >&2
    exit 1
  fi
  AUTH_FLAGS=(
    -authenticationKeyPath "${KEY_FILE}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
fi

typeset -a EXTRA_XCODEBUILD_FLAGS=()
if [[ -n "${DERIVED_DATA_PATH:-}" ]]; then
  EXTRA_XCODEBUILD_FLAGS+=(-derivedDataPath "${DERIVED_DATA_PATH}")
fi
if [[ -n "${CLONED_SOURCE_PACKAGES_DIR:-}" ]]; then
  EXTRA_XCODEBUILD_FLAGS+=(-clonedSourcePackagesDirPath "${CLONED_SOURCE_PACKAGES_DIR}")
fi
if [[ -n "${XCODEBUILD_EXTRA_FLAGS:-}" ]]; then
  EXTRA_XCODEBUILD_FLAGS+=(${=XCODEBUILD_EXTRA_FLAGS})
fi

deploy_platform() {
  local target_platform="$1"
  local destination=""
  local app_plist_rel=""
  local should_sign_archive="false"

  case "${target_platform}" in
    ios)
      destination="generic/platform=iOS"
      app_plist_rel="Products/Applications/Display.app/Info.plist"
      if [[ "${SIGN_ARCHIVE}" == "yes" ]]; then
        should_sign_archive="true"
      fi
      ;;
    maccatalyst)
      destination="generic/platform=macOS,variant=Mac Catalyst"
      app_plist_rel="Products/Applications/Display.app/Contents/Info.plist"
      if [[ "${SIGN_ARCHIVE}" != "no" ]]; then
        should_sign_archive="true"
      fi
      ;;
    *)
      echo "Error: Unsupported platform '${target_platform}' (expected ios or maccatalyst)." >&2
      exit 1
      ;;
  esac

  local archive_path="${WORK_DIR}/Display-${target_platform}.xcarchive"
  local export_path="${WORK_DIR}/Export-${target_platform}"
  local export_plist="${WORK_DIR}/ExportOptions-${target_platform}.plist"

  typeset -a build_settings=(
    "CURRENT_PROJECT_VERSION=${BUILD_NUMBER}"
  )
  if [[ -n "${MARKETING_VERSION}" ]]; then
    build_settings+=("MARKETING_VERSION=${MARKETING_VERSION}")
  fi
  if [[ -n "${OTHER_SWIFT_FLAGS_OVERRIDE:-}" ]]; then
    build_settings+=("OTHER_SWIFT_FLAGS=${OTHER_SWIFT_FLAGS_OVERRIDE}")
  fi

  typeset -a archive_signing_args=()
  if [[ "${DRY_RUN}" == "true" || "${should_sign_archive}" == "false" ]]; then
    build_settings+=("CODE_SIGNING_ALLOWED=NO")
  else
    build_settings+=(
      "DEVELOPMENT_TEAM=${APPLE_TEAM_ID}"
      "CODE_SIGN_STYLE=Automatic"
    )
    archive_signing_args=(-allowProvisioningUpdates "${AUTH_FLAGS[@]}")
  fi

  echo "==> Archiving Display (${target_platform}, build ${BUILD_NUMBER})..."
  xcodebuild archive \
    -workspace "${WORKSPACE_PATH}" \
    -scheme Display \
    -destination "${destination}" \
    -archivePath "${archive_path}" \
    "${archive_signing_args[@]}" \
    "${EXTRA_XCODEBUILD_FLAGS[@]}" \
    "${build_settings[@]}"

  local app_plist="${archive_path}/${app_plist_rel}"
  if [[ ! -f "${app_plist}" ]]; then
    echo "Error: Expected Info.plist not found at ${app_plist}" >&2
    exit 1
  fi

  local bundle_id
  local bundle_version
  local non_exempt
  bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${app_plist}")"
  bundle_version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${app_plist}")"
  non_exempt="$(/usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "${app_plist}")"
  echo "==> Verified archive: ${bundle_id} (build ${bundle_version}, ITSAppUsesNonExemptEncryption=${non_exempt})"

  if [[ "${DRY_RUN}" == "true" ]]; then
    echo "==> Dry run succeeded for ${target_platform} (upload skipped)."
    return 0
  fi

  local internal_xml="<false/>"
  if [[ "${INTERNAL_ONLY}" == "true" ]]; then
    internal_xml="<true/>"
  fi

  cat <<EOF > "${export_plist}"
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
	<true/>
	<key>uploadSymbols</key>
	<true/>
	<key>testFlightInternalTestingOnly</key>
	${internal_xml}
</dict>
</plist>
EOF

  echo "==> Exporting & uploading ${target_platform} archive to App Store Connect / TestFlight..."
  xcodebuild -exportArchive \
    -archivePath "${archive_path}" \
    -exportOptionsPlist "${export_plist}" \
    -exportPath "${export_path}" \
    -allowProvisioningUpdates \
    "${AUTH_FLAGS[@]}"

  echo "==> Uploaded Display (${target_platform}, build ${BUILD_NUMBER}) to TestFlight."
}

case "${PLATFORM}" in
  ios)
    deploy_platform ios
    ;;
  maccatalyst)
    deploy_platform maccatalyst
    ;;
  all)
    deploy_platform ios
    deploy_platform maccatalyst
    ;;
  *)
    echo "Error: Invalid --platform '${PLATFORM}' (expected ios, maccatalyst, or all)." >&2
    exit 1
    ;;
esac
