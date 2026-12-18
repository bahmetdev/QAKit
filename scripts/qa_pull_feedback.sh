#!/bin/zsh

set -euo pipefail

device_udid="${QAKIT_DEVICE_UDID:-}"
out_dir="${QAKIT_QA_FEEDBACK_DIR:-$HOME/qa-notes/feedback}"
bundle_id="${QAKIT_BUNDLE_ID:-}"
best_effort="false"
timeout_seconds=""

usage() {
  cat <<'EOF'
Usage: ./qa_pull_feedback.sh --bundle-id <id> [options]

Copies Documents/qa-feedback from the target iPhone app container into a local
directory (default: ~/qa-notes/feedback) before QA notes generation or install.

Options:
  --bundle-id <id>    App bundle identifier (required unless QAKIT_BUNDLE_ID is set)
  --device-udid <id>  Target iPhone UDID (default: paired/reachable iPhone)
  --out <dir>         Destination directory (default: ~/qa-notes/feedback)
  --timeout <sec>     devicectl copy timeout in seconds (default: 8 with --best-effort, else 30)
  --best-effort       Exit 0 with a short note when iPhone or qa-feedback is unavailable
  -h, --help          Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device-udid)
      [[ $# -ge 2 && -n "$2" ]] || { print -u2 -- 'Missing value for --device-udid'; exit 1; }
      device_udid="$2"
      shift 2
      ;;
    --out)
      [[ $# -ge 2 && -n "$2" ]] || { print -u2 -- 'Missing value for --out'; exit 1; }
      out_dir="$2"
      shift 2
      ;;
    --bundle-id)
      [[ $# -ge 2 && -n "$2" ]] || { print -u2 -- 'Missing value for --bundle-id'; exit 1; }
      bundle_id="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 && "$2" == <-> && "$2" -gt 0 ]] || { print -u2 -- 'Expected positive integer for --timeout'; exit 1; }
      timeout_seconds="$2"
      shift 2
      ;;
    --best-effort)
      best_effort="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      print -u2 -- "Unknown argument: $1"
      usage >&2
      exit 1
      ;;
  esac
done

[[ -n "$bundle_id" ]] || {
  print -u2 -- 'Missing --bundle-id (or QAKIT_BUNDLE_ID).'
  exit 1
}

resolve_paired_iphone_udid() {
  local devices_json
  devices_json="$(mktemp "${TMPDIR:-/tmp}/qakit-devices.XXXXXX")" || return 1
  if ! xcrun devicectl list devices --timeout 20 --json-output "$devices_json" >/dev/null 2>&1; then
    rm -f "$devices_json"
    return 1
  fi
  local udid=""
  udid="$(/usr/bin/python3 -I - "$devices_json" <<'PY'
import json, sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
all_udids = []
reachable = []
wired = []
for dev in data.get("result", {}).get("devices", []):
    hw = dev.get("hardwareProperties", {})
    conn = dev.get("connectionProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality") != "physical":
        continue
    if conn.get("pairingState") != "paired":
        continue
    dtype = hw.get("deviceType") or ""
    ptype = hw.get("productType") or ""
    if dtype != "iPhone" and not ptype.startswith("iPhone"):
        continue
    u = hw.get("udid") or ""
    if not u:
        continue
    all_udids.append(u)
    tunnel = conn.get("tunnelState") or "unavailable"
    transport = conn.get("transportType") or ""
    if tunnel != "unavailable" and transport:
        reachable.append(u)
        if transport == "wired":
            wired.append(u)

if len(reachable) == 1:
    print(reachable[0])
elif len(reachable) > 1 and len(wired) == 1:
    print(wired[0])
elif not reachable and len(all_udids) == 1:
    print(all_udids[0])
PY
  )"
  rm -f "$devices_json"
  [[ -n "$udid" ]] || return 1
  print -r -- "$udid"
}

format_devicectl_failure() {
  local log_path="$1"
  /usr/bin/python3 -I - "$log_path" <<'PY'
import re, sys

try:
    text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
except OSError:
    text = ""

lines = [line.strip() for line in text.splitlines() if line.strip()]
errors = [l for l in lines if l.startswith("ERROR:")]
reasons = []
for l in lines:
    m = re.match(r'(?:NSLocalizedDescription|NSLocalizedFailureReason)\s*=\s*"([^"]+)"', l)
    if m:
        reasons.append(m.group(1))
msg = " - ".join([errors[-1]] + reasons[:1]) if errors else (reasons[0] if reasons else (lines[-1] if lines else "devicectl failed"))
msg = re.sub(r'\b[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4,}){1,5}\b', '<device-id>', msg)
msg = re.sub(r'\b[0-9A-Fa-f]{20,64}\b', '<device-id>', msg)
print(msg[:220])
PY
}

out_dir="${out_dir/#\~/$HOME}"
if [[ -z "$device_udid" ]]; then
  device_udid="$(resolve_paired_iphone_udid)" || device_udid=""
fi

if [[ -z "$device_udid" ]]; then
  if [[ "$best_effort" == 'true' ]]; then
    print -- 'Skipped Documents/qa-feedback pull: no single reachable/paired iPhone found.'
    exit 0
  fi
  print -u2 -- 'No single reachable/paired iPhone found.'
  exit 1
fi

[[ "$device_udid" =~ '^[A-Fa-f0-9-]{20,64}$' ]] || {
  print -u2 -- 'Device UDID has an invalid format.'
  exit 1
}

if [[ -z "$timeout_seconds" ]]; then
  [[ "$best_effort" == 'true' ]] && timeout_seconds='8' || timeout_seconds='30'
fi

mkdir -p "$out_dir"
copy_log="$(mktemp "${TMPDIR:-/tmp}/qakit-feedback.XXXXXX")"
trap 'rm -f "$copy_log"' EXIT

if xcrun devicectl device copy from \
  --device "$device_udid" \
  --domain-type appDataContainer \
  --domain-identifier "$bundle_id" \
  --source Documents/qa-feedback \
  --destination "$out_dir" \
  --timeout "$timeout_seconds" >"$copy_log" 2>&1; then
  typeset -a feedback_files=()
  feedback_files=("$out_dir"/**/feedback.json(N))
  if (( ${#feedback_files[@]} > 0 )); then
    latest_dir="${${(@On)feedback_files}[1]:h:t}"
    print -- "Pulled Documents/qa-feedback to $out_dir (${#feedback_files[@]} feedback.json file(s), latest: $latest_dir)."
  else
    print -- "Pulled Documents/qa-feedback to $out_dir (no feedback.json files yet)."
  fi
  exit 0
fi

err_line="$(format_devicectl_failure "$copy_log")"
if [[ "$best_effort" == 'true' ]]; then
  print -- "Skipped Documents/qa-feedback pull: ${err_line:-iPhone unreachable or no Documents/qa-feedback yet}."
  exit 0
fi

print -u2 -- "Failed to pull Documents/qa-feedback: ${err_line:-unknown devicectl error}"
exit 1
