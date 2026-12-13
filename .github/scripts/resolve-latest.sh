#!/usr/bin/env bash
# Prints versions.env with the newest Unbound release and the SHA-256 of its signed tarball.
# Usage: GH_TOKEN=... resolve-latest.sh versions.env   (from the root of the repository)
set -euo pipefail

file=${1:?usage: resolve-latest.sh versions.env}
current() {
  sed -n "s/^$1=//p" "$file"
}

tag=$(gh api repos/NLnetLabs/unbound/releases/latest --jq .tag_name)
if [[ ! "$tag" =~ ^release-([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "::error::Unexpected Unbound release tag: '$tag'" >&2
  exit 1
fi
version=${BASH_REMATCH[1]}

# Never go back: the pinned version only moves forward
if [[ "$(printf '%s\n%s\n' "$(current UNBOUND_VERSION)" "$version" | sort -V | tail -1)" != "$version" ]] ||
  [[ "$version" == "$(current UNBOUND_VERSION)" ]]; then
  cat "$file"
  exit 0
fi

signer=$(sed -n 's/^ARG UNBOUND_SIGNER=\([0-9A-F]\{40\}\)$/\1/p' Dockerfile)
if [[ -z "$signer" ]]; then
  echo "::error::The Dockerfile pins no UNBOUND_SIGNER" >&2
  exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tarball="unbound-$version.tar.gz"
for f in "$tarball" "$tarball.asc" "$tarball.sha256"; do
  curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/$f" "https://nlnetlabs.nl/downloads/unbound/$f"
done

# The tarball must carry a valid signature of the pinned key, and match its published SHA-256
gpg --dearmor <nlnetlabs-signing-key.asc >"$tmp/key.gpg"
status=$(gpgv --keyring "$tmp/key.gpg" --status-fd 1 "$tmp/$tarball.asc" "$tmp/$tarball" 2>/dev/null || true)
if ! grep -qE "^\[GNUPG:\] VALIDSIG $signer " <<<"$status"; then
  echo "::error::$tarball has no valid signature of $signer" >&2
  exit 1
fi
sha256=$(sha256sum "$tmp/$tarball" | cut -d' ' -f1)
published=$(grep -oE '^[0-9a-f]{64}' "$tmp/$tarball.sha256" || true)
if [[ "$sha256" != "$published" ]]; then
  echo "::error::$tarball has SHA-256 $sha256, $tarball.sha256 says '$published'" >&2
  exit 1
fi

# Values from upstream stay data and never become part of a sed script
declare -A new=([UNBOUND_VERSION]=$version [UNBOUND_SHA256]=$sha256)
while IFS= read -r line || [[ -n "$line" ]]; do
  key=${line%%=*}
  if [[ "$line" == *=* && -n "${new[$key]+x}" ]]; then
    printf '%s=%s\n' "$key" "${new[$key]}"
  else
    printf '%s\n' "$line"
  fi
done <"$file"
