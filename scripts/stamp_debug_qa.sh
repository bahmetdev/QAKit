#!/bin/sh
set -eu

# Reusable Debug-only QA notes bundler for Xcode script build phases.
# Usage from an Xcode Run Script phase:
#   QA_NOTES_FILE="${QA_NOTES_FILE:-}" QA_NOTES_RESOURCE_NAME="QANotes.json" /path/to/stamp_debug_qa.sh
# Non-Debug builds remove any stale notes file and exit 0 immediately.

resource_name="${QA_NOTES_RESOURCE_NAME:-QANotes}"
resource_name="${resource_name%.json}.json"
notes_dst="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/${resource_name}"

if [ "${CONFIGURATION:-Release}" != "Debug" ]; then
  rm -f "${notes_dst}"
  exit 0
fi

src="${QA_NOTES_FILE:-}"
if [ -n "${src}" ]; then
  if [ -f "${src}" ]; then
    mkdir -p "$(dirname "${notes_dst}")"
    if ! cmp -s "${src}" "${notes_dst}"; then
      cp "${src}" "${notes_dst}"
    fi
    /usr/bin/python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "${notes_dst}" >/dev/null 2>&1 ||
      echo "warning: QA_NOTES_FILE is not valid JSON; the QA notes sheet will not appear"
  else
    rm -f "${notes_dst}"
    echo "warning: QA_NOTES_FILE not found: ${src}"
  fi
else
  rm -f "${notes_dst}"
fi
