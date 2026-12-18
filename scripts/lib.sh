#!/bin/zsh
# Shared helpers for Display.swiftpm build, verification, archive, and TestFlight scripts.

set -euo pipefail

SCRIPT_DIR="${${(%):-%x}:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
EXPECTED_BUNDLE_ID="tools.ars.display"

log_info() {
  printf '==> %s\n' "$*"
}

log_error() {
  printf 'Error: %s\n' "$*" >&2
}

load_local_env() {
  local env_file="${ENV_FILE:-${REPO_ROOT}/.env.local}"
  if [[ "${LOAD_ENV_LOCAL:-true}" == "true" && -f "${env_file}" ]]; then
    set -a
    source "${env_file}"
    set +a
  fi
}

resolve_git_branch() {
  if [[ -n "${GIT_BRANCH_OVERRIDE:-}" ]]; then
    printf '%s\n' "${GIT_BRANCH_OVERRIDE}"
    return 0
  fi
  if [[ "${GITHUB_REF_TYPE:-}" == "branch" && -n "${GITHUB_REF_NAME:-}" ]]; then
    printf '%s\n' "${GITHUB_REF_NAME}"
    return 0
  fi
  git -C "${REPO_ROOT}" symbolic-ref --quiet --short HEAD 2>/dev/null || true
}

is_commit_on_release_branch() {
  local current_branch
  current_branch="$(resolve_git_branch)"
  if [[ "${current_branch}" == "release" ]]; then
    return 0
  fi
  if [[ "${current_branch}" == "develop" ]]; then
    return 1
  fi
  local ref=""
  for ref in "refs/heads/release" "refs/remotes/origin/release" "refs/remotes/github/release"; do
    if git -C "${REPO_ROOT}" show-ref --verify --quiet "${ref}"; then
      if git -C "${REPO_ROOT}" merge-base --is-ancestor HEAD "${ref}"; then
        return 0
      fi
    fi
  done
  return 1
}

extract_default_marketing_version() {
  python3 - "${REPO_ROOT}/Package.swift" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'displayVersion:\s*"([^"]+)"', text)
if not m:
    sys.exit("Could not find displayVersion in Package.swift")
print(m.group(1))
PY
}

normalize_marketing_version() {
  local raw="$1"
  raw="${raw#v}"
  if [[ ! "${raw}" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
    log_error "Invalid marketing version '${1}' (expected X.Y or X.Y.Z)."
    return 1
  fi
  printf '%s\n' "${raw}"
}

validate_build_number() {
  local bn="$1"
  if [[ ! "${bn}" =~ ^[0-9]+(\.[0-9]+){0,2}$ || "${#bn}" -gt 18 ]]; then
    log_error "Invalid build number '${bn}' (must be 1-3 dot-separated non-negative integers, max 18 chars)."
    return 1
  fi
}

compute_build_number() {
  local channel="$1"
  local seq="0"
  case "${channel}" in
    dry-run)
      seq="0"
      ;;
    internal)
      seq="1"
      ;;
    external-prep)
      seq="2"
      ;;
    *)
      log_error "Unknown channel '${channel}' for build number generation."
      return 1
      ;;
  esac
  local commit_count
  commit_count="$(git -C "${REPO_ROOT}" rev-list --count HEAD)"
  local bn="${commit_count}.${seq}"
  validate_build_number "${bn}"
  printf '%s\n' "${bn}"
}

# xcodebuild requires a real directory (not a symlink) whose name ends with .swiftpm
stage_swiftpm_workspace() {
  local temp_root="$1"
  if [[ "${REPO_ROOT:t}" == *.swiftpm && "${FORCE_STAGE_WORKSPACE:-false}" != "true" ]]; then
    printf '%s\n' "${REPO_ROOT}"
    return 0
  fi
  local staged="${temp_root}/Display.swiftpm"
  mkdir -p "${staged}"
  rsync -a \
    --exclude='.git' \
    --exclude='.build' \
    --exclude='build' \
    --exclude='DerivedData' \
    --exclude='*.xcarchive' \
    --exclude='.env.local' \
    --exclude='*.p8' \
    "${REPO_ROOT}/" "${staged}/"
  printf '%s\n' "${staged}"
}

build_extra_xcodebuild_flags() {
  REPLY_XCODEBUILD_FLAGS=()
  if [[ -n "${DERIVED_DATA_PATH:-}" ]]; then
    REPLY_XCODEBUILD_FLAGS+=(-derivedDataPath "${DERIVED_DATA_PATH}")
  fi
  if [[ -n "${CLONED_SOURCE_PACKAGES_DIR:-}" ]]; then
    REPLY_XCODEBUILD_FLAGS+=(-clonedSourcePackagesDirPath "${CLONED_SOURCE_PACKAGES_DIR}")
  fi
  if [[ -n "${XCODEBUILD_EXTRA_FLAGS:-}" ]]; then
    REPLY_XCODEBUILD_FLAGS+=(${=XCODEBUILD_EXTRA_FLAGS})
  fi
}
