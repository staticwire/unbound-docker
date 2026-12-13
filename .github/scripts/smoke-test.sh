#!/usr/bin/env bash
# Builds the image of versions.env for one platform, or takes a published one, and runs it the way
# the nodes do. Usage: smoke-test.sh build linux/amd64 | smoke-test.sh image <ref>
set -euo pipefail

mode=${1:?usage: smoke-test.sh build <platform> | image <ref>}
arg=${2:?usage: smoke-test.sh build <platform> | image <ref>}
here=$(dirname "$0")
out=$("$here/read-versions.sh" versions.env)
version=$(sed -n 's/^version=//p' <<<"$out")

case $mode in
  build)
    args=()
    while IFS= read -r a; do
      args+=(--build-arg "$a")
    done < <(sed -n '/^build-args<</,/^EOF_/{/^build-args<</d;/^EOF_/d;p}' <<<"$out")
    image=smoke:unbound
    docker buildx build --platform "$arg" "${args[@]}" --load -t "$image" .
    ;;
  image)
    image=$arg
    docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image" >/dev/null
    ;;
  *)
    echo "usage: smoke-test.sh build <platform> | image <ref>" >&2
    exit 2
    ;;
esac

id=smoke-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')
cleanup() {
  docker rm -f "$id" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
fail() {
  echo "::error::$image: $*" >&2
  docker logs "$id" 2>&1 | tail -20 >&2 || true
  exit 1
}
run() {
  docker run --rm --read-only --cap-drop ALL --network none "$@"
}

# Version, linked libraries and modules: none of the modules left out may come back
info=$(run --entrypoint unbound "$image" -V)
grep -qx "Version $version" <<<"$info" || fail "expected Unbound $version: $(head -1 <<<"$info")"
grep -qx 'Linked modules: dns64 respip validator iterator' <<<"$info" ||
  fail "unexpected modules: $(grep 'Linked modules' <<<"$info")"
if grep -q 'DNSCrypt' <<<"$info"; then fail "DNSCrypt is built in"; fi
libs=$(run --entrypoint ldd "$image" /usr/sbin/unbound | awk '{ print $1 }' | sort)
extra=$(grep -vxE '/lib/ld-musl-[a-z0-9_]+\.so\.1|libc\.musl-[a-z0-9_]+\.so\.1|libssl\.so\.3|libcrypto\.so\.3|libevent-2\.1\.so\.7' <<<"$libs" || true)
[[ -z "$extra" ]] || fail "unbound links libraries it should not: $extra"
run --entrypoint unbound-checkconf "$image" >/dev/null || fail "unbound-checkconf rejects the configuration"

# The trust anchor must hold the root KSK of 2024 (key tag 38696)
run --entrypoint cat "$image" /usr/share/dnssec-root/trusted-key.key | python3 -I -c '
import base64, struct, sys
tags = set()
for line in sys.stdin:
    f = line.split()
    if len(f) < 7 or f[2] != "DNSKEY":
        continue
    rdata = struct.pack("!HBB", int(f[3]), int(f[4]), int(f[5])) + base64.b64decode("".join(f[6:]))
    ac = sum(b if i % 2 else b << 8 for i, b in enumerate(rdata))
    tags.add((ac + (ac >> 16)) & 0xFFFF)
print(sorted(tags))
sys.exit(0 if 38696 in tags else 1)' || fail "the trust anchor lacks key tag 38696"

# The service: a user-defined bridge network as on the nodes, a read-only root, no capabilities
docker network create "$id" >/dev/null
# The health check of the image runs every 2 seconds here, so the test does not wait 30
docker run -d --name "$id" --network "$id" --read-only --cap-drop ALL --health-interval 2s "$image" >/dev/null
[[ "$(docker exec "$id" id -u)" == 10001 ]] || fail "the image does not run as uid 10001"
for _ in $(seq 60); do
  health=$(docker inspect --format '{{.State.Health.Status}}' "$id")
  [[ "$health" == starting ]] || break
  sleep 2
done
[[ "$health" == healthy ]] || fail "the health check reports '$health'"
ip=$(docker inspect --format "{{(index .NetworkSettings.Networks \"$id\").IPAddress}}" "$id")

query() {
  python3 -I "$here/dns-query.py" "$ip" "$@"
}
got=$(query nlnetlabs.nl A)
[[ "$got" == "NOERROR ad=1" ]] || fail "nlnetlabs.nl A: expected 'NOERROR ad=1', got '$got'"
got=$(query dnssec-failed.org A)
[[ "$got" == "SERVFAIL ad=0" ]] || fail "dnssec-failed.org A: expected 'SERVFAIL ad=0', got '$got'"
got=$(query version.bind TXT CH)
[[ "$got" == "REFUSED ad=0" ]] || fail "version.bind CH TXT: expected 'REFUSED ad=0', got '$got'"

echo "$image: Unbound $version, healthy, validates DNSSEC over TLS forwarders: OK"
