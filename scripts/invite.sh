#!/bin/zsh
# Responsibility: Send or resend TestFlight tester invitations via the App Store Connect REST API.
# Supports both internal testers (App Store Connect team members) and external beta testers,
# while preserving the policy of never auto-submitting builds to Apple Beta App Review or App Store release.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/lib.sh"
load_local_env

usage() {
  cat <<'EOF'
Usage:
  ./scripts/invite.sh --email <address> [options]

Sends a TestFlight invitation for Display (tools.ars.display) via the App Store Connect API.
Requires ASC_KEY_ID, ASC_ISSUER_ID, and ASC_KEY_PATH (or ASC_KEY_P8) in .env.local or environment.

Options:
  --email <address>                   Target Apple ID / email address (required)
  --channel <auto|internal|external>  Invitation channel (default: auto)
                                        auto:     Use 'internal' if the email belongs to an active
                                                  App Store Connect user; otherwise prompt for an
                                                  explicit channel choice
                                        internal: Add to an internal TestFlight group (immediate,
                                                  no Apple Beta App Review required)
                                        external: Add to an external TestFlight group (requires an
                                                  external-eligible build approved in App Store Connect;
                                                  never auto-submits to Beta App Review)
  --group <name>                      Target Beta Group name (default: 'Internal Testing' or 'External Testing')
  --first-name <name>                 Tester first name when creating a new record
  --last-name <name>                  Tester last name when creating a new record
  --invite-asc-user                   When inviting a non-team email to 'internal', send an App Store Connect
                                      user invitation (DEVELOPER role scoped to Display) first
  --resend                            Explicitly request re-sending the TestFlight invitation email
  --dry-run                           Query App Store Connect state and print planned actions without mutating
  -h, --help                          Show this help message
EOF
}

EMAIL=""
CHANNEL="auto"
GROUP_NAME=""
FIRST_NAME=""
LAST_NAME=""
INVITE_ASC_USER="false"
RESEND="false"
DRY_RUN="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --email)
      EMAIL="${2:?Missing value for --email}"
      shift 2
      ;;
    --channel)
      CHANNEL="${2:?Missing value for --channel}"
      shift 2
      ;;
    --group)
      GROUP_NAME="${2:?Missing value for --group}"
      shift 2
      ;;
    --first-name)
      FIRST_NAME="${2:?Missing value for --first-name}"
      shift 2
      ;;
    --last-name)
      LAST_NAME="${2:?Missing value for --last-name}"
      shift 2
      ;;
    --invite-asc-user)
      INVITE_ASC_USER="true"
      shift
      ;;
    --resend)
      RESEND="true"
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
      log_error "Unknown option: $1"
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "${EMAIL}" ]]; then
  log_error "--email <address> is required."
  usage >&2
  exit 1
fi

if [[ ! "${EMAIL}" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; then
  log_error "Invalid email address '${EMAIL}'."
  exit 1
fi

case "${CHANNEL}" in
  auto|internal|external)
    ;;
  *)
    log_error "Invalid --channel '${CHANNEL}' (expected auto, internal, or external)."
    exit 1
    ;;
esac

if [[ -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" ]]; then
  log_error "ASC_KEY_ID and ASC_ISSUER_ID are required to send TestFlight invitations via the App Store Connect API."
  log_error "Configure ASC_KEY_ID, ASC_ISSUER_ID, and ASC_KEY_PATH (or ASC_KEY_P8) in .env.local or environment."
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/display-invite.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT INT TERM

KEY_FILE=""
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

python3 - \
  "${ASC_KEY_ID}" \
  "${ASC_ISSUER_ID}" \
  "${KEY_FILE}" \
  "${EXPECTED_BUNDLE_ID}" \
  "${EMAIL}" \
  "${CHANNEL}" \
  "${GROUP_NAME}" \
  "${FIRST_NAME}" \
  "${LAST_NAME}" \
  "${INVITE_ASC_USER}" \
  "${RESEND}" \
  "${DRY_RUN}" <<'PY'
from __future__ import annotations

import base64
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

(
    key_id,
    issuer_id,
    key_file,
    bundle_id,
    email,
    channel,
    group_name_arg,
    first_name_arg,
    last_name_arg,
    invite_asc_user_str,
    resend_str,
    dry_run_str,
) = sys.argv[1:13]

invite_asc_user = invite_asc_user_str == "true"
resend = resend_str == "true"
dry_run = dry_run_str == "true"
email_lower = email.strip().lower()
API_BASE = "https://api.appstoreconnect.apple.com"


def info(msg: str) -> None:
    print(f"==> {msg}")


def fail(msg: str) -> "None":
    print(f"Error: {msg}", file=sys.stderr)
    sys.exit(1)


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def make_jwt() -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
    payload = b64url(
        json.dumps(
            {
                "iss": issuer_id,
                "iat": now,
                "exp": now + 300,
                "aud": "appstoreconnect-v1",
            },
            separators=(",", ":"),
        ).encode()
    )
    signing_input = f"{header}.{payload}".encode("ascii")
    der = subprocess.check_output(["/usr/bin/openssl", "dgst", "-sha256", "-sign", key_file], input=signing_input)
    idx = 2 + (der[1] - 0x80 if der[1] & 0x80 else 0)
    rlen = der[idx + 1]
    r = der[idx + 2 : idx + 2 + rlen].lstrip(b"\x00").rjust(32, b"\x00")
    idx += 2 + rlen
    slen = der[idx + 1]
    s = der[idx + 2 : idx + 2 + slen].lstrip(b"\x00").rjust(32, b"\x00")
    return f"{header}.{payload}.{b64url(r + s)}"


TOKEN = make_jwt()


def format_asc_errors(body_text: str) -> str:
    try:
        parsed = json.loads(body_text)
        errs = parsed.get("errors", [])
        if errs:
            parts = []
            for e in errs:
                code = e.get("code", "")
                title = e.get("title", "")
                detail = e.get("detail", "")
                parts.append(f"[{code}] {title}: {detail}".strip(": "))
            return "; ".join(parts)
    except Exception:
        pass
    return body_text.strip() or "Unknown API error"


def asc_request(method: str, path: str, payload: dict | None = None, allow_statuses: tuple[int, ...] = ()) -> tuple[int, dict]:
    url = path if path.startswith("http") else f"{API_BASE}{path}"
    headers = {
        "Authorization": f"Bearer {TOKEN}",
        "Accept": "application/json",
    }
    data_bytes = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data_bytes = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data_bytes, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            raw = resp.read()
            if not raw:
                return resp.status, {}
            return resp.status, json.loads(raw.decode("utf-8"))
    except urllib.error.HTTPError as e:
        raw_err = e.read().decode("utf-8", errors="replace")
        if e.code in allow_statuses:
            try:
                return e.code, json.loads(raw_err) if raw_err else {}
            except Exception:
                return e.code, {"raw": raw_err}
        fail(f"App Store Connect API {method} {path} returned HTTP {e.code}: {format_asc_errors(raw_err)}")
    except Exception as e:
        fail(f"Failed to reach App Store Connect API ({method} {path}): {e}")


def derive_names(addr: str, default_first: str, default_last: str) -> tuple[str, str]:
    if default_first and default_last:
        return default_first, default_last
    local = addr.split("@", 1)[0]
    tokens = [t for t in re.split(r"[._+-]+", local) if t]
    inferred_first = tokens[0].capitalize() if tokens else "Beta"
    inferred_last = tokens[1].capitalize() if len(tokens) > 1 else "Tester"
    return (default_first or inferred_first), (default_last or inferred_last)


# 1. Resolve App record
info(f"Looking up App Store Connect record for '{bundle_id}'...")
_, apps_resp = asc_request(
    "GET",
    "/v1/apps?" + urllib.parse.urlencode({"filter[bundleId]": bundle_id, "limit": "1"}),
)
apps = apps_resp.get("data", [])
if not apps:
    fail(
        f"App record for bundleId '{bundle_id}' does not exist in App Store Connect yet. "
        "Create the App record in App Store Connect first."
    )
app_id = apps[0]["id"]
app_name = apps[0].get("attributes", {}).get("name", "Display")

# 2. Inspect uploaded builds
_, builds_resp = asc_request(
    "GET",
    "/v1/builds?" + urllib.parse.urlencode({"filter[app]": app_id, "limit": "50"}),
)
all_builds = builds_resp.get("data", [])
valid_builds = [
    b
    for b in all_builds
    if b.get("attributes", {}).get("processingState") == "VALID"
    and not b.get("attributes", {}).get("expired", False)
]
processing_builds = [
    b for b in all_builds if b.get("attributes", {}).get("processingState") == "PROCESSING"
]
valid_builds.sort(key=lambda b: b.get("attributes", {}).get("uploadedDate", ""), reverse=True)

# 3. Inspect App Store Connect team users and pending user invitations
_, users_resp = asc_request("GET", "/v1/users?limit=200")
asc_user = None
for u in users_resp.get("data", []):
    uname = (u.get("attributes", {}).get("username") or "").strip().lower()
    if uname == email_lower:
        asc_user = u
        break

pending_user_invite = None
if asc_user is None:
    st, inv_resp = asc_request("GET", "/v1/userInvitations?limit=200", allow_statuses=(403,))
    if st == 200:
        for inv in inv_resp.get("data", []):
            inv_email = (inv.get("attributes", {}).get("email") or "").strip().lower()
            if inv_email == email_lower:
                pending_user_invite = inv
                break

# 4. Resolve target channel
resolved_channel = channel
if channel == "auto":
    if asc_user is not None:
        resolved_channel = "internal"
        info(f"Detected '{email}' as an active App Store Connect user; using 'internal' TestFlight channel.")
    elif pending_user_invite is not None:
        fail(
            f"An App Store Connect user invitation is already pending for '{email}'. "
            "Have the recipient accept that invitation email first, then re-run this script "
            "(or pass '--channel external' for external testing)."
        )
    elif invite_asc_user:
        resolved_channel = "internal"
    else:
        fail(
            f"'{email}' is not an active App Store Connect team user. Choose one explicitly:\n"
            f"  1) Internal testing (no Beta App Review; invites to ASC Users & Access first):\n"
            f"     ./scripts/invite.sh --email {email} --channel internal --invite-asc-user\n"
            f"  2) External testing (requires an external-prep build approved in App Store Connect):\n"
            f"     ./scripts/invite.sh --email {email} --channel external"
        )

# 5. Handle internal ASC user prerequisite / app visibility
if resolved_channel == "internal":
    if asc_user is None:
        if pending_user_invite is not None:
            fail(
                f"An App Store Connect user invitation is already pending for '{email}'. "
                "Once accepted, re-run './scripts/invite.sh --email " + email + "' to add them to Internal Testing."
            )
        if not invite_asc_user:
            fail(
                f"'{email}' is not in App Store Connect Users & Access. "
                f"Re-run with '--invite-asc-user' to send an App Store Connect user invitation first."
            )
        first_name, last_name = derive_names(email, first_name_arg, last_name_arg)
        if dry_run:
            info(
                f"[DRY-RUN] Would send App Store Connect user invitation (role=DEVELOPER, visibleApps=[{app_name}]) "
                f"to '{email}' ({first_name} {last_name})."
            )
            sys.exit(0)
        info(f"Sending App Store Connect user invitation to '{email}' (role=DEVELOPER, app={app_name})...")
        asc_request(
            "POST",
            "/v1/userInvitations",
            {
                "data": {
                    "type": "userInvitations",
                    "attributes": {
                        "email": email,
                        "firstName": first_name,
                        "lastName": last_name,
                        "roles": ["DEVELOPER"],
                        "allAppsVisible": False,
                        "provisioningAllowed": False,
                    },
                    "relationships": {
                        "visibleApps": {
                            "data": [{"type": "apps", "id": app_id}],
                        }
                    },
                }
            },
        )
        info(
            f"Sent App Store Connect user invitation to '{email}'. "
            f"After '{email}' accepts the Apple invitation email, re-run './scripts/invite.sh --email {email}' "
            "to add them to the Internal Testing group and send the TestFlight build invite."
        )
        sys.exit(0)

    user_attrs = asc_user.get("attributes", {})
    if not user_attrs.get("allAppsVisible", False):
        st, vis_resp = asc_request("GET", f"/v1/users/{asc_user['id']}/visibleApps?limit=200", allow_statuses=(403,))
        if st == 200:
            vis_ids = {item["id"] for item in vis_resp.get("data", [])}
            if app_id not in vis_ids:
                if dry_run:
                    info(f"[DRY-RUN] Would grant '{email}' visibility to app '{app_name}' ({app_id}).")
                else:
                    info(f"Granting '{email}' access to app '{app_name}'...")
                    asc_request(
                        "POST",
                        f"/v1/users/{asc_user['id']}/relationships/visibleApps",
                        {"data": [{"type": "apps", "id": app_id}]},
                        allow_statuses=(403, 409),
                    )

    if not valid_builds:
        if processing_builds:
            fail(
                f"No VALID build is ready for '{app_name}' yet ({len(processing_builds)} build(s) still PROCESSING). "
                "Wait a few minutes for App Store Connect processing to finish, then re-run."
            )
        fail(
            f"No processed TestFlight builds exist for '{app_name}' ({bundle_id}) on App Store Connect. "
            "Upload a build first (on 'release' branch: './scripts/testflight.sh --mode internal'), then re-run."
        )

# 6. Resolve or create target Beta Group
want_internal = resolved_channel == "internal"
default_group_name = "Internal Testing" if want_internal else "External Testing"
target_group_name = group_name_arg or default_group_name

_, groups_resp = asc_request(
    "GET",
    "/v1/betaGroups?" + urllib.parse.urlencode({"filter[app]": app_id, "limit": "100"}),
)
matching_type_groups = [
    g
    for g in groups_resp.get("data", [])
    if bool(g.get("attributes", {}).get("isInternalGroup", False)) == want_internal
]

target_group = None
if group_name_arg:
    for g in matching_type_groups:
        if g.get("attributes", {}).get("name") == group_name_arg:
            target_group = g
            break
else:
    for g in matching_type_groups:
        if g.get("attributes", {}).get("name") == default_group_name:
            target_group = g
            break
    if target_group is None and matching_type_groups:
        if want_internal:
            matching_type_groups.sort(
                key=lambda g: bool(g.get("attributes", {}).get("hasAccessToAllBuilds", False)),
                reverse=True,
            )
        target_group = matching_type_groups[0]

if target_group is None:
    group_attrs: dict = {
        "name": target_group_name,
        "isInternalGroup": want_internal,
    }
    if want_internal:
        group_attrs["hasAccessToAllBuilds"] = True
    if dry_run:
        info(f"[DRY-RUN] Would create {'internal' if want_internal else 'external'} beta group '{target_group_name}'.")
        group_id = "<new-group>"
        group_has_all_builds = want_internal
    else:
        info(f"Creating {'internal' if want_internal else 'external'} beta group '{target_group_name}'...")
        _, created_group = asc_request(
            "POST",
            "/v1/betaGroups",
            {
                "data": {
                    "type": "betaGroups",
                    "attributes": group_attrs,
                    "relationships": {
                        "app": {"data": {"type": "apps", "id": app_id}},
                    },
                }
            },
        )
        target_group = created_group["data"]
        group_id = target_group["id"]
        group_has_all_builds = bool(target_group.get("attributes", {}).get("hasAccessToAllBuilds", False))
else:
    group_id = target_group["id"]
    target_group_name = target_group.get("attributes", {}).get("name", target_group_name)
    group_has_all_builds = bool(target_group.get("attributes", {}).get("hasAccessToAllBuilds", False))
    info(f"Using existing {'internal' if want_internal else 'external'} beta group '{target_group_name}' ({group_id}).")

# 7. Check / attach build on the Beta Group
group_ready_for_invite = False
if group_id == "<new-group>":
    group_ready_for_invite = want_internal and bool(valid_builds)
else:
    _, group_builds_resp = asc_request("GET", f"/v1/betaGroups/{group_id}/builds?limit=50")
    active_group_builds = [
        b
        for b in group_builds_resp.get("data", [])
        if b.get("attributes", {}).get("processingState") == "VALID"
        and not b.get("attributes", {}).get("expired", False)
    ]
    if active_group_builds or (want_internal and group_has_all_builds and valid_builds):
        group_ready_for_invite = True
    elif want_internal and valid_builds:
        latest_build = valid_builds[0]
        latest_ver = latest_build.get("attributes", {}).get("version", latest_build["id"])
        if dry_run:
            info(f"[DRY-RUN] Would attach build {latest_ver} ({latest_build['id']}) to internal group '{target_group_name}'.")
        else:
            info(f"Attaching build {latest_ver} to internal group '{target_group_name}'...")
            asc_request(
                "POST",
                f"/v1/betaGroups/{group_id}/relationships/builds",
                {"data": [{"type": "builds", "id": latest_build["id"]}]},
                allow_statuses=(409,),
            )
        group_ready_for_invite = True
    elif not want_internal:
        # Respect DECISIONS.md: never auto-submit builds to External Beta App Review.
        # Only attach if an external-eligible build is already APPROVED for Beta App Review.
        external_candidates = [
            b
            for b in valid_builds
            if b.get("attributes", {}).get("buildAudienceType") != "INTERNAL_ONLY"
        ]
        approved_build = None
        for b in external_candidates:
            st, sub_resp = asc_request(
                "GET",
                f"/v1/builds/{b['id']}/betaAppReviewSubmission",
                allow_statuses=(404,),
            )
            sub_data = sub_resp.get("data") if st == 200 else None
            if sub_data and sub_data.get("attributes", {}).get("betaReviewState") == "APPROVED":
                approved_build = b
                break
        if approved_build is not None:
            bver = approved_build.get("attributes", {}).get("version", approved_build["id"])
            if dry_run:
                info(f"[DRY-RUN] Would attach approved external build {bver} to '{target_group_name}'.")
            else:
                info(f"Attaching approved external build {bver} to '{target_group_name}'...")
                asc_request(
                    "POST",
                    f"/v1/betaGroups/{group_id}/relationships/builds",
                    {"data": [{"type": "builds", "id": approved_build["id"]}]},
                    allow_statuses=(409,),
                )
            group_ready_for_invite = True

# 8. Find or create Beta Tester and link to the Beta Group
_, testers_resp = asc_request(
    "GET",
    "/v1/betaTesters?" + urllib.parse.urlencode({"filter[email]": email, "limit": "50"}),
)
beta_tester = None
for t in testers_resp.get("data", []):
    if (t.get("attributes", {}).get("email") or "").strip().lower() == email_lower:
        beta_tester = t
        break

if beta_tester is None and want_internal:
    _, app_testers_resp = asc_request(
        "GET",
        "/v1/betaTesters?" + urllib.parse.urlencode({"filter[apps]": app_id, "limit": "200"}),
    )
    for t in app_testers_resp.get("data", []):
        if (t.get("attributes", {}).get("email") or "").strip().lower() == email_lower:
            beta_tester = t
            break

user_first = asc_user.get("attributes", {}).get("firstName", "") if asc_user else ""
user_last = asc_user.get("attributes", {}).get("lastName", "") if asc_user else ""
first_name, last_name = derive_names(email, first_name_arg or user_first, last_name_arg or user_last)

if dry_run:
    if beta_tester is None:
        info(f"[DRY-RUN] Would create betaTester '{email}' ({first_name} {last_name}) in group '{target_group_name}'.")
    else:
        info(f"[DRY-RUN] Would ensure betaTester '{email}' ({beta_tester['id']}) is in group '{target_group_name}'.")
    if group_ready_for_invite:
        info(f"[DRY-RUN] Would trigger TestFlight betaTesterInvitation for '{email}' on app '{app_name}'.")
    else:
        info(
            f"[DRY-RUN] Group '{target_group_name}' has no Beta-Review-approved build attached yet; "
            "tester would be staged in group pending manual build review/assignment in App Store Connect."
        )
    sys.exit(0)

tester_created = False
if beta_tester is None:
    info(f"Registering '{email}' in beta group '{target_group_name}'...")
    _, created_tester = asc_request(
        "POST",
        "/v1/betaTesters",
        {
            "data": {
                "type": "betaTesters",
                "attributes": {
                    "email": email,
                    "firstName": first_name,
                    "lastName": last_name,
                },
                "relationships": {
                    "betaGroups": {
                        "data": [{"type": "betaGroups", "id": group_id}],
                    }
                },
            }
        },
    )
    beta_tester = created_tester["data"]
    tester_created = True
else:
    info(f"Ensuring '{email}' ({beta_tester['id']}) is assigned to beta group '{target_group_name}'...")
    asc_request(
        "POST",
        f"/v1/betaGroups/{group_id}/relationships/betaTesters",
        {"data": [{"type": "betaTesters", "id": beta_tester["id"]}]},
        allow_statuses=(409,),
    )

# 9. Send / resend TestFlight invitation email when the group has an active build
if not group_ready_for_invite:
    info(
        f"Added '{email}' to external beta group '{target_group_name}'. "
        "Note: No Beta-Review-approved external build is attached yet. "
        "Per project policy, upload an external-prep build ('./scripts/testflight.sh --mode external-prep') "
        "and submit/assign it in App Store Connect; TestFlight will email the invitation once approved."
    )
    sys.exit(0)

if not tester_created or resend:
    info(f"Triggering TestFlight invitation email to '{email}'...")
else:
    info(f"Confirming TestFlight invitation dispatch for '{email}'...")

inv_status, inv_body = asc_request(
    "POST",
    "/v1/betaTesterInvitations",
    {
        "data": {
            "type": "betaTesterInvitations",
            "relationships": {
                "app": {"data": {"type": "apps", "id": app_id}},
                "betaTester": {"data": {"type": "betaTesters", "id": beta_tester["id"]}},
            },
        }
    },
    allow_statuses=(409, 422),
)

if inv_status in (200, 201):
    info(f"Successfully sent TestFlight invitation to '{email}' (channel={resolved_channel}, group='{target_group_name}').")
else:
    detail = format_asc_errors(json.dumps(inv_body))
    info(
        f"Tester '{email}' is active in '{target_group_name}' "
        f"(explicit invite endpoint returned HTTP {inv_status}: {detail})."
    )
PY
