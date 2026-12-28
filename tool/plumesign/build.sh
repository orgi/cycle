#!/usr/bin/env bash
# Builds Impactor 2.7.3's command-line signer (plumesign, MIT) with
# impactor-2.7.3-login.patch into .cache/plumesign-patched/, where tool/install
# and run.sh use it. Needs cargo; takes about 2 minutes.
#
#   tool/plumesign/build.sh              # in a temporary folder, removed after
#   tool/plumesign/build.sh <work dir>   # keeps the build there, faster next time
#
# Why: since December 2026 Apple's login refuses stock 2.7.3 —
#   503     the identity says "<macOS;" (it has to be "<Mac OS X;")
#   -20970  the identity the helper servers hand out, even for valid accounts
#   -22406  Impactor ignored that Apple asked for "s2k_fo" password hashing
# The patch follows nab138/isideload. Drop all this once an Impactor release
# newer than 2.7.3 logs in by itself.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$here/../../.cache/plumesign-patched"
if [[ $# -gt 0 ]]; then
  mkdir -p "$1"; work="$(realpath "$1")"
else
  work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fi
mkdir -p "$work/src" "$out"
curl -fsSL -m 60 -o "$work/src.tgz" https://api.github.com/repos/claration/Impactor/tarball/v2.7.3
tar xzf "$work/src.tgz" -C "$work/src" --strip-components=1
patch -d "$work/src" -p1 < "$here/impactor-2.7.3-login.patch"
cd "$work/src"
export CARGO_HOME="$work/cargo-home" CARGO_TARGET_DIR="$work/target" CARGO_PROFILE_RELEASE_DEBUG=false \
  CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16 \
  CARGO_PROFILE_RELEASE_INCREMENTAL=false CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=off
nice cargo build --release --locked -p plumesign
install -m 755 "$work/target/release/plumesign" "$out/plumesign"
echo ">> Built $(realpath "$out/plumesign")"
