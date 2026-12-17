#!/bin/zsh
# Unified orchestrator for local and CI execution.
# Default mode is 'dry-run' so accidental invocation never uploads to App Store Connect.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/lib.sh"
load_local_env

usage() {
  cat <<'EOF'
Usage: ./scripts/testflight.sh [options]

Orchestrates verification, archiving, signing, and TestFlight distribution.
Defaults to '--mode dry-run' so accidental execution never uploads to App Store Connect.

Modes (--mode):
  dry-run         Verify config + unit tests + build unsigned archive + validate Info.plist (default)
  verify-only     Run config checks, unit tests, and unsigned iOS build check only
  internal        Verify + archive + sign + upload internal-only build (restricted to 'release' branch)
  external-prep   Verify + archive + sign + upload external-eligible build (restricted to 'release' branch;
                  does NOT auto-submit to External Beta Review or App Store)

Options:
  --mode <dry-run|verify-only|internal|external-prep>  Execution mode (default: dry-run)
  --platform <ios|maccatalyst|all>                     Target platform (default: ios)
  --build-number <number>                              Explicit CFBundleVersion override
  --marketing-version <version>                        Explicit CFBundleShortVersionString override
  --skip-tests                                         Skip unit tests during verification
  --skip-if-exists                                     Skip upload cleanly if build number already exists
  --allow-non-release-branch                           Local-only override for branch guard (rejected in CI)
  --dry-run                                            Alias for --mode dry-run
  -h, --help                                           Show this help message
EOF
}

MODE="${MODE:-dry-run}"
PLATFORM="${PLATFORM:-ios}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
SKIP_TESTS="false"
SKIP_IF_EXISTS="false"
ALLOW_NON_RELEASE_BRANCH="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="${2:?Missing value for --mode}"
      shift 2
      ;;
    --dry-run)
      MODE="dry-run"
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
    --skip-tests)
      SKIP_TESTS="true"
      shift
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

case "${MODE}" in
  verify-only)
    typeset -a verify_args=()
    if [[ "${SKIP_TESTS}" == "true" ]]; then
      verify_args+=(--skip-tests)
    fi
    exec zsh "${SCRIPT_DIR}/verify.sh" "${verify_args[@]}"
    ;;
  dry-run|internal|external-prep)
    ;;
  *)
    log_error "Invalid --mode '${MODE}' (expected dry-run, verify-only, internal, or external-prep)."
    exit 1
    ;;
esac

typeset -a PLATFORMS=()
case "${PLATFORM}" in
  ios)
    PLATFORMS=(ios)
    ;;
  maccatalyst)
    PLATFORMS=(maccatalyst)
    ;;
  all)
    PLATFORMS=(ios maccatalyst)
    ;;
  *)
    log_error "Invalid --platform '${PLATFORM}' (expected ios, maccatalyst, or all)."
    exit 1
    ;;
esac

typeset -a COMMON_VERSION_ARGS=()
if [[ -n "${BUILD_NUMBER}" ]]; then
  COMMON_VERSION_ARGS+=(--build-number "${BUILD_NUMBER}")
fi
if [[ -n "${MARKETING_VERSION}" ]]; then
  COMMON_VERSION_ARGS+=(--marketing-version "${MARKETING_VERSION}")
fi

typeset -a DIST_EXTRA_ARGS=()
if [[ "${SKIP_IF_EXISTS}" == "true" ]]; then
  DIST_EXTRA_ARGS+=(--skip-if-exists)
fi
if [[ "${ALLOW_NON_RELEASE_BRANCH}" == "true" ]]; then
  DIST_EXTRA_ARGS+=(--allow-non-release-branch)
fi

# Fail fast BEFORE compiling if distribution is requested without release branch or valid credentials!
typeset -a TARGET_PLATFORMS=()
if [[ "${MODE}" == "internal" || "${MODE}" == "external-prep" ]]; then
  for p in "${PLATFORMS[@]}"; do
    # Capture preflight output to detect if --skip-if-exists determined the build is already uploaded
    PREFLIGHT_OUT="$(zsh "${SCRIPT_DIR}/distribute.sh" \
      --preflight-only \
      --channel "${MODE}" \
      --platform "${p}" \
      "${COMMON_VERSION_ARGS[@]}" \
      "${DIST_EXTRA_ARGS[@]}")"
    printf '%s\n' "${PREFLIGHT_OUT}"
    if [[ "${PREFLIGHT_OUT}" == *"skipping duplicate upload"* ]]; then
      continue
    fi
    TARGET_PLATFORMS+=("${p}")
  done
  if [[ ${#TARGET_PLATFORMS[@]} -eq 0 ]]; then
    log_info "All requested platform builds already exist; nothing to upload."
    exit 0
  fi
else
  TARGET_PLATFORMS=("${PLATFORMS[@]}")
fi

# Run verification (config + unit tests; skip redundant generic iOS build since archive.sh builds Release next)
typeset -a VERIFY_ARGS=(--skip-ios-build)
if [[ "${SKIP_TESTS}" == "true" ]]; then
  VERIFY_ARGS+=(--skip-tests)
fi
zsh "${SCRIPT_DIR}/verify.sh" "${VERIFY_ARGS[@]}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-orchestrator.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

for p in "${TARGET_PLATFORMS[@]}"; do
  ARCHIVE_OUT="${WORK_DIR}/Display-${p}.xcarchive"
  typeset -a ARCHIVE_ARGS=(
    --archive-path "${ARCHIVE_OUT}"
    --platform "${p}"
    --channel "${MODE}"
    "${COMMON_VERSION_ARGS[@]}"
  )
  # Mac Catalyst requires archive-time signing to embed App Sandbox / Camera / Audio Input entitlements
  if [[ "${MODE}" != "dry-run" && "${p}" == "maccatalyst" ]]; then
    ARCHIVE_ARGS+=(--sign-archive)
  fi

  zsh "${SCRIPT_DIR}/archive.sh" "${ARCHIVE_ARGS[@]}"

  if [[ "${MODE}" == "internal" || "${MODE}" == "external-prep" ]]; then
    SKIP_ASC_API_PREFLIGHT=true zsh "${SCRIPT_DIR}/distribute.sh" \
      --channel "${MODE}" \
      --archive-path "${ARCHIVE_OUT}" \
      "${DIST_EXTRA_ARGS[@]}"
  fi
done

if [[ "${MODE}" == "dry-run" ]]; then
  log_info "Dry run completed successfully (no upload performed)."
fi
