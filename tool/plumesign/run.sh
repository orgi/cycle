#!/usr/bin/env bash
# Runs the patched plumesign (see build.sh) in Impactor's Flatpak sandbox, so it
# keeps its login where Impactor does. Log in, in a real terminal (the password
# is visible while typing):
#
#   tool/plumesign/run.sh account login -u <Apple ID>
set -euo pipefail
dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/.cache/plumesign-patched"
[[ -x "$dir/plumesign" ]] || { echo "Not built yet: run tool/plumesign/build.sh first."; exit 1; }
exec flatpak run --filesystem="$dir:ro" --command="$dir/plumesign" dev.khcrysalis.PlumeImpactor "$@"
