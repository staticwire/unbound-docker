#!/usr/bin/env bash
# Checks versions.env and the lists in alpine-packages and prints version, inputs (SHA-256 over what
# reaches the image, from the build stage on) and build-args; any unexpected value stops the run.
set -euo pipefail

file=${1:?usage: read-versions.sh versions.env}
root=$(dirname "$file")

declare -A pattern=(
  [UNBOUND_VERSION]='^[0-9]+\.[0-9]+\.[0-9]+$'
  [UNBOUND_SHA256]='^[0-9a-f]{64}$'
  [NGTCP2_VERSION]='^[0-9]+\.[0-9]+\.[0-9]+$'
  [NGTCP2_SHA256]='^[0-9a-f]{64}$'
)

declare -A value=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -z "$line" || "$line" == \#* ]] && continue
  if [[ ! "$line" =~ ^([A-Z0-9_]+)=(.*)$ ]]; then
    echo "::error::$file: unexpected line: $line" >&2
    exit 1
  fi
  key=${BASH_REMATCH[1]}
  val=${BASH_REMATCH[2]}
  if [[ -z "${pattern[$key]+x}" ]]; then
    echo "::error::$file: unknown key $key" >&2
    exit 1
  fi
  if [[ -n "${value[$key]+x}" ]]; then
    echo "::error::$file: $key is set twice" >&2
    exit 1
  fi
  if [[ ! "$val" =~ ${pattern[$key]} ]]; then
    echo "::error::$file: $key has an unexpected value: '$val'" >&2
    exit 1
  fi
  value[$key]=$val
done <"$file"

for key in "${!pattern[@]}"; do
  if [[ -z "${value[$key]+x}" ]]; then
    echo "::error::$file: $key is missing" >&2
    exit 1
  fi
done

# alpine-packages holds one file per architecture, and every line is one installed package as
# apk info -v prints it
lists=()
for list in "$root"/alpine-packages/*.txt; do
  [[ -e "$list" ]] || break
  if [[ ! "$(basename "$list")" =~ ^[a-z0-9]+\.txt$ ]] || ! grep -qE '^libssl3-[0-9]' "$list" ||
    grep -vqE '^[a-z0-9][a-z0-9._+-]*-[0-9][0-9a-z._]*-r[0-9]+$' "$list"; then
    echo "::error::$list is not a list of Alpine packages with libssl3 in it" >&2
    exit 1
  fi
  lists+=("$list")
done
if ((${#lists[@]} == 0)); then
  echo "::error::$root/alpine-packages has no list" >&2
  exit 1
fi

build=$(sed -n '/^FROM .* AS build$/,$p' "$root/Dockerfile")
if [[ -z "$build" ]]; then
  echo "::error::$root/Dockerfile has no build stage" >&2
  exit 1
fi

inputs=$({
  grep -vE '^[[:space:]]*(#|$)' "$file"
  grep -vE '^[[:space:]]*(#|$)' <<<"$build"
  for list in "${lists[@]}"; do
    basename "$list"
    cat "$list"
  done
  cat "$root/unbound.conf" "$root/docker-entrypoint.sh"
} | sha256sum | cut -d' ' -f1)

echo "version=${value[UNBOUND_VERSION]}"
echo "inputs=$inputs"
delimiter="EOF_$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
echo "build-args<<$delimiter"
for key in $(printf '%s\n' "${!value[@]}" | sort); do
  echo "$key=${value[$key]}"
done
echo "$delimiter"
