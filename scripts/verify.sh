#!/bin/zsh
# Responsibility: Configuration integrity check, unit test execution, and unsigned build verification.
# Safe for local development, Pull Requests, and develop pushes. Never signs or uploads.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/lib.sh"

usage() {
  cat <<'EOF'
Usage: ./scripts/verify.sh [options]

Verifies Package.swift / Info.plist / AppIcon integrity, runs unit tests, and checks iOS compilation.
Never accesses signing credentials or App Store Connect.

Options:
  --config-only     Verify Package.swift, Info.plist, and AppIcon metadata only
  --skip-tests      Skip unit test execution
  --skip-ios-build  Skip unsigned generic iOS build check (used when archive.sh runs immediately after)
  -h, --help        Show this help message
EOF
}

CONFIG_ONLY="false"
SKIP_TESTS="false"
SKIP_IOS_BUILD="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-only)
      CONFIG_ONLY="true"
      shift
      ;;
    --skip-tests)
      SKIP_TESTS="true"
      shift
      ;;
    --skip-ios-build)
      SKIP_IOS_BUILD="true"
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

log_info "Checking Package.swift, Info.plist, and AppIcon integrity..."
python3 - "${REPO_ROOT}" "${EXPECTED_BUNDLE_ID}" <<'PY'
import json
import os
import plistlib
import re
import subprocess
import sys

repo_root = sys.argv[1]
expected_bundle_id = sys.argv[2]
errors = []

pkg_path = os.path.join(repo_root, "Package.swift")
if not os.path.isfile(pkg_path):
    errors.append("Package.swift is missing.")
else:
    pkg = open(pkg_path, encoding="utf-8").read()
    if f'bundleIdentifier: "{expected_bundle_id}"' not in pkg:
        errors.append(f'Package.swift must set bundleIdentifier: "{expected_bundle_id}".')
    if not re.search(r'displayVersion:\s*"[0-9]+(\.[0-9]+){1,2}"', pkg):
        errors.append("Package.swift must define a valid displayVersion (e.g. \"1.0\").")
    if not re.search(r'bundleVersion:\s*"[0-9]+(\.[0-9]+){0,2}"', pkg):
        errors.append("Package.swift must define bundleVersion (re-add if Xcode reset Package.swift).")
    if 'appIcon: .asset("AppIcon")' not in pkg or ".placeholder(" in pkg:
        errors.append('Package.swift must use appIcon: .asset("AppIcon") instead of a placeholder icon.')
    if 'additionalInfoPlistContentFilePath: "Info.plist"' not in pkg:
        errors.append('Package.swift must include additionalInfoPlistContentFilePath: "Info.plist".')
    for cap in ("camera", "microphone"):
        m = re.search(rf'\.{cap}\(\s*purposeString:\s*"([^"]*)"\s*\)', pkg)
        if not m:
            errors.append(f"Package.swift is missing .{cap}(purposeString: ...).")
        elif len(m.group(1).strip()) < 20 or m.group(1).strip() in ("Video Input", "Audio Input"):
            errors.append(f"Package.swift .{cap} purposeString is too generic for TestFlight review: '{m.group(1)}'.")

plist_path = os.path.join(repo_root, "Info.plist")
if not os.path.isfile(plist_path):
    errors.append("Info.plist is missing.")
else:
    with open(plist_path, "rb") as f:
        plist = plistlib.load(f)
    if plist.get("ITSAppUsesNonExemptEncryption") is not False:
        errors.append("Info.plist must set ITSAppUsesNonExemptEncryption = false.")
    if plist.get("NSCameraUseExternalDeviceType") is not True:
        errors.append("Info.plist must set NSCameraUseExternalDeviceType = true.")

icon_dir = os.path.join(repo_root, "Sources", "Assets.xcassets", "AppIcon.appiconset")
contents_path = os.path.join(icon_dir, "Contents.json")
if not os.path.isfile(contents_path):
    errors.append("Sources/Assets.xcassets/AppIcon.appiconset/Contents.json is missing.")
else:
    contents = json.load(open(contents_path, encoding="utf-8"))
    images = contents.get("images", [])
    filename = images[0].get("filename") if images else None
    if not filename:
        errors.append("AppIcon.appiconset/Contents.json does not reference an icon filename.")
    else:
        icon_file = os.path.join(icon_dir, filename)
        if not os.path.isfile(icon_file):
            errors.append(f"AppIcon image file is missing: {icon_file}")
        else:
            sips = subprocess.check_output(
                ["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", icon_file],
                text=True,
            )
            if "pixelWidth: 1024" not in sips or "pixelHeight: 1024" not in sips:
                errors.append("AppIcon must be 1024x1024 pixels.")
            if "hasAlpha: no" not in sips:
                errors.append("AppIcon must not contain an alpha channel (TestFlight requirement).")

if errors:
    for err in errors:
        print(f"Error: {err}", file=sys.stderr)
    sys.exit(1)
PY
log_info "Configuration and asset checks passed."

if [[ "${CONFIG_ONLY}" == "true" ]]; then
  exit 0
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-verify.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

build_extra_xcodebuild_flags
typeset -a EXTRA_FLAGS=("${REPLY_XCODEBUILD_FLAGS[@]}")
typeset -a SWIFT_FLAGS_SETTING=()
if [[ -n "${OTHER_SWIFT_FLAGS_OVERRIDE:-}" ]]; then
  SWIFT_FLAGS_SETTING=("OTHER_SWIFT_FLAGS=${OTHER_SWIFT_FLAGS_OVERRIDE}")
fi

# Stage an ephemeral .swiftpm with AppTests target so Xcode-managed Package.swift stays untouched.
if [[ "${SKIP_TESTS}" != "true" ]]; then
  TEST_WORKSPACE="${WORK_DIR}/DisplayTests.swiftpm"
  mkdir -p "${TEST_WORKSPACE}/Sources" "${TEST_WORKSPACE}/Tests"
  cp "${REPO_ROOT}/Info.plist" "${TEST_WORKSPACE}/Info.plist"
  cp "${REPO_ROOT}/Sources/App.swift" "${TEST_WORKSPACE}/Sources/App.swift"
  cp "${REPO_ROOT}/Tests/Tests.swift" "${TEST_WORKSPACE}/Tests/Tests.swift"

  python3 - "${REPO_ROOT}/Package.swift" "${TEST_WORKSPACE}/Package.swift" <<'PY'
import sys
pkg = open(sys.argv[1], encoding="utf-8").read()
target_snippet = """        .executableTarget(
            name: "App",
            path: "Sources"
        )"""
replacement = target_snippet + """,
        .testTarget(
            name: "AppTests",
            dependencies: ["App"],
            path: "Tests"
        )"""
if target_snippet not in pkg:
    sys.exit("Error: Unexpected targets layout in Package.swift; cannot stage AppTests.")
open(sys.argv[2], "w", encoding="utf-8").write(pkg.replace(target_snippet, replacement, 1))
PY

  local_test_action="test"
  if [[ "${VERIFY_BUILD_FOR_TESTING_ONLY:-false}" == "true" ]]; then
    local_test_action="build-for-testing"
  fi

  log_info "Running unit tests (${local_test_action}) on Mac Catalyst..."
  xcodebuild "${local_test_action}" \
    -workspace "${TEST_WORKSPACE}" \
    -scheme Display \
    -destination "platform=macOS,variant=Mac Catalyst" \
    "${EXTRA_FLAGS[@]}" \
    "${SWIFT_FLAGS_SETTING[@]}" \
    CODE_SIGNING_ALLOWED=NO
fi

if [[ "${SKIP_IOS_BUILD}" != "true" ]]; then
  WORKSPACE_PATH="$(stage_swiftpm_workspace "${WORK_DIR}")"
  log_info "Verifying unsigned iOS build..."
  xcodebuild build \
    -workspace "${WORKSPACE_PATH}" \
    -scheme Display \
    -destination "generic/platform=iOS" \
    "${EXTRA_FLAGS[@]}" \
    "${SWIFT_FLAGS_SETTING[@]}" \
    CODE_SIGNING_ALLOWED=NO
fi

log_info "Verification succeeded."
