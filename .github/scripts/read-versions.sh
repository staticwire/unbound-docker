#!/usr/bin/env bash
# Checks versions.env and alpine-packages.txt and prints step outputs: version, inputs (SHA-256
# over every build input of the image) and build-args; any unexpected value stops the run.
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

# Every line of alpine-packages.txt is one installed package as apk info -v prints it
if ! grep -qE '^libssl3-[0-9]' "$root/alpine-packages.txt" ||
  grep -vqE '^[a-z0-9][a-z0-9._+-]*-[0-9][0-9a-z._]*-r[0-9]+$' "$root/alpine-packages.txt"; then
  echo "::error::$root/alpine-packages.txt is not a list of Alpine packages with libssl3 in it" >&2
  exit 1
fi

inputs=$({
  grep -vE '^[[:space:]]*(#|$)' "$file" "$root/Dockerfile"
  cat "$root/alpine-packages.txt" "$root/unbound.conf" "$root/docker-entrypoint.sh" \
    "$root/nlnetlabs-signing-key.asc" "$root/ngtcp2-signing-key.asc"
} | sha256sum | cut -d' ' -f1)

echo "version=${value[UNBOUND_VERSION]}"
echo "inputs=$inputs"
delimiter="EOF_$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
echo "build-args<<$delimiter"
for key in $(printf '%s\n' "${!value[@]}" | sort); do
  echo "$key=${value[$key]}"
done
echo "$delimiter"
