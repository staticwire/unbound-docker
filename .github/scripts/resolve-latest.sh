#!/usr/bin/env bash
# Prints versions.env with the newest releases of Unbound and ngtcp2 and the SHA-256 of their
# signed tarballs. Usage: GH_TOKEN=... resolve-latest.sh versions.env   (from the repository root)
set -euo pipefail

file=${1:?usage: resolve-latest.sh versions.env}
current() {
  sed -n "s/^$1=//p" "$file"
}
signer() {
  local fpr
  fpr=$(sed -n "s/^ARG $1=\([0-9A-F]\{40\}\)\$/\1/p" Dockerfile)
  if [[ -z "$fpr" ]]; then
    echo "::error::The Dockerfile pins no $1" >&2
    exit 1
  fi
  echo "$fpr"
}
# True when $2 is a newer version than $1: pinned versions only move forward
newer() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$2" ]]
}
# Checks that $2 carries a valid signature of a key in $1 whose primary fingerprint is $3
verify() {
  local status
  status=$(gpgv --keyring "$tmp/$1.gpg" --status-fd 1 "$2.asc" "$2" 2>/dev/null || true)
  if ! grep -qE "^\[GNUPG:\] VALIDSIG [0-9A-F]{40} .* $3\$" <<<"$status"; then
    echo "::error::$(basename "$2") has no valid signature of $3" >&2
    exit 1
  fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for key in nlnetlabs-signing-key.asc ngtcp2-signing-key.asc; do
  gpg --dearmor <"$key" >"$tmp/$key.gpg"
done
declare -A new=()

# Unbound: the latest release, at once, since its releases carry the security fixes
tag=$(gh api repos/NLnetLabs/unbound/releases/latest --jq .tag_name)
if [[ ! "$tag" =~ ^release-([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "::error::Unexpected Unbound release tag: '$tag'" >&2
  exit 1
fi
version=${BASH_REMATCH[1]}
if newer "$(current UNBOUND_VERSION)" "$version"; then
  tarball="unbound-$version.tar.gz"
  for f in "$tarball" "$tarball.asc" "$tarball.sha256"; do
    curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/$f" "https://nlnetlabs.nl/downloads/unbound/$f"
  done
  verify nlnetlabs-signing-key.asc "$tmp/$tarball" "$(signer UNBOUND_SIGNER)"
  sha256=$(sha256sum "$tmp/$tarball" | cut -d' ' -f1)
  published=$(grep -oE '^[0-9a-f]{64}' "$tmp/$tarball.sha256" || true)
  if [[ "$sha256" != "$published" ]]; then
    echo "::error::$tarball has SHA-256 $sha256, $tarball.sha256 says '$published'" >&2
    exit 1
  fi
  new[UNBOUND_VERSION]=$version
  new[UNBOUND_SHA256]=$sha256
fi

# ngtcp2: the latest release, at once; GitHub records the SHA-256 of each asset on upload, and it
# must match the tarball and checksums.txt
tag=$(gh api repos/ngtcp2/ngtcp2/releases/latest --jq .tag_name)
if [[ ! "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "::error::Unexpected ngtcp2 release tag: '$tag'" >&2
  exit 1
fi
version=${BASH_REMATCH[1]}
if newer "$(current NGTCP2_VERSION)" "$version"; then
  tarball="ngtcp2-$version.tar.gz"
  for f in "$tarball" "$tarball.asc" checksums.txt; do
    gh release download "$tag" --repo ngtcp2/ngtcp2 --pattern "$f" --dir "$tmp"
  done
  verify ngtcp2-signing-key.asc "$tmp/$tarball" "$(signer NGTCP2_SIGNER)"
  sha256=$(sha256sum "$tmp/$tarball" | cut -d' ' -f1)
  digest=$(gh api "repos/ngtcp2/ngtcp2/releases/tags/$tag" --jq ".assets[] | select(.name == \"$tarball\") | .digest")
  if [[ "$digest" != "sha256:$sha256" ]]; then
    echo "::error::$tarball has SHA-256 $sha256, GitHub records '$digest'" >&2
    exit 1
  fi
  if ! grep -qxF "$sha256  $tarball" "$tmp/checksums.txt"; then
    echo "::error::checksums.txt of $tag has no line for $tarball with SHA-256 $sha256" >&2
    exit 1
  fi
  new[NGTCP2_VERSION]=$version
  new[NGTCP2_SHA256]=$sha256
fi

# Values from upstream stay data and never become part of a sed script
while IFS= read -r line || [[ -n "$line" ]]; do
  key=${line%%=*}
  if [[ "$line" == *=* && -n "${new[$key]+x}" ]]; then
    printf '%s=%s\n' "$key" "${new[$key]}"
  else
    printf '%s\n' "$line"
  fi
done <"$file"
