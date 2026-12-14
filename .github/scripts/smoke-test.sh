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

# Version, modules and linked libraries: DoH needs libnghttp2, DoQ libngtcp2, DNSCrypt
# libsodium, dnstap libprotobuf-c, the Redis backend of cachedb libhiredis, and ipset libmnl
info=$(run --entrypoint unbound "$image" -V)
grep -qx "Version $version" <<<"$info" || fail "expected Unbound $version: $(head -1 <<<"$info")"
grep -qx 'Linked modules: dns64 cachedb subnetcache ipset respip validator iterator' <<<"$info" ||
  fail "unexpected modules: $(grep 'Linked modules' <<<"$info")"
grep -qx 'DNSCrypt feature available' <<<"$info" || fail "DNSCrypt is not built in"
for name in unbound ngtcp2; do
  want=$(sed -n "s/^${name^^}_VERSION=//p" <<<"$out")
  got=$(docker image inspect "$image" --format "{{index .Config.Labels \"io.github.staticwire.unbound-docker.$name.version\"}}")
  [[ -n "$want" && "$got" == "$want" ]] || fail "the $name label says '$got', not '$want'"
done
libs=$(run --entrypoint ldd "$image" /usr/sbin/unbound | awk '{ print $1 }' | sort)
wanted='libssl\.so\.3|libcrypto\.so\.3|libevent-2\.1\.so\.7|libnghttp2\.so\.[0-9]+|libprotobuf-c\.so\.[0-9]+|libhiredis\.so\.[0-9.]+|libsodium\.so\.[0-9]+|libngtcp2\.so\.[0-9]+|libngtcp2_crypto_ossl\.so\.[0-9]+|libmnl\.so\.[0-9]+'
extra=$(grep -vxE "/lib/ld-musl-[a-z0-9_]+\.so\.1|libc\.musl-[a-z0-9_]+\.so\.1|$wanted" <<<"$libs" || true)
[[ -z "$extra" ]] || fail "unbound links libraries it should not: $extra"
for lib in libnghttp2 libprotobuf-c libhiredis libsodium libngtcp2 libngtcp2_crypto_ossl libmnl; do
  grep -q "^$lib\.so\." <<<"$libs" || fail "unbound does not link $lib"
done
for tool in unbound-checkconf unbound-control; do
  run --entrypoint "$tool" "$image" -h >/dev/null 2>&1 || [[ $? == 1 ]] || fail "$tool does not run"
done
run --entrypoint unbound-checkconf "$image" >/dev/null || fail "unbound-checkconf rejects the configuration"
run --entrypoint grep "$image" -q '^gcc-[0-9]' /usr/share/doc/unbound-docker/build-packages.txt ||
  fail "build-packages.txt does not list the compiler"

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
for name in version.bind trustanchor.unbound; do
  got=$(query "$name" TXT CH)
  [[ "$got" == "REFUSED ad=0" ]] || fail "$name CH TXT: expected 'REFUSED ad=0', got '$got'"
done

# docker-entrypoint gives a thread to each usable CPU, and IPv6 when the kernel has it
cpus=$(docker exec "$id" nproc)
grep -qx "docker-entrypoint: $cpus threads, IPv6 yes" <(docker logs "$id" 2>&1) ||
  fail "expected $cpus threads and IPv6 on start"
if docker exec "$id" grep -q '^0\{31\}1 ' /proc/net/if_inet6; then
  grep -qx 'Address: 127.0.0.1' <(docker exec "$id" busybox nslookup -type=a localhost ::1) ||
    fail "no answer on ::1"
fi
quota=smoke-quota-$id
docker run -d --name "$quota" --read-only --cap-drop ALL --network none --cpus 1.5 "$image" >/dev/null
sleep 2
grep -qx 'docker-entrypoint: 2 threads, IPv6 yes' <(docker logs "$quota" 2>&1) ||
  { docker rm -f "$quota" >/dev/null; fail "expected 2 threads under --cpus 1.5"; }
docker rm -f "$quota" >/dev/null

# Without IPv6 in the kernel, socket(AF_INET6) fails with EAFNOSUPPORT. The shipped
# configuration then must answer and log no error about its IPv6 forwarders.
nov6=$(mktemp -d)
printf '%s\n' '{"defaultAction":"SCMP_ACT_ALLOW","syscalls":[{"names":["socket"],"action":"SCMP_ACT_ERRNO","errnoRet":97,"args":[{"index":0,"value":10,"op":"SCMP_CMP_EQ"}]}]}' >"$nov6/seccomp.json"
docker rm -f "$id" >/dev/null
docker run -d --name "$id" --network "$id" --read-only --cap-drop ALL --no-healthcheck \
  --security-opt "seccomp=$nov6/seccomp.json" --entrypoint unbound "$image" -d -p >/dev/null
rm -rf "$nov6"
ip=$(docker inspect --format "{{(index .NetworkSettings.Networks \"$id\").IPAddress}}" "$id")
sleep 2
got=$(query nlnetlabs.nl A)
[[ "$got" == "NOERROR ad=1" ]] || fail "without IPv6, nlnetlabs.nl A: expected 'NOERROR ad=1', got '$got'"
if grep -q 'error:' <(docker logs "$id" 2>&1); then
  fail "without IPv6 the log has errors"
fi

# Own configuration with no user or chroot: DoT and DoQ on 853 and DoH on 443 with a throwaway
# certificate, the subnet module, and unbound-control on a unix socket in a tmpfs
custom=$(mktemp -d)
cleanup_custom() {
  cleanup
  rm -rf "$custom"
}
trap cleanup_custom EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=smoke \
  -keyout "$custom/key.pem" -out "$custom/cert.pem" 2>/dev/null
# uid 10001 in the container reads the files of the runner user
chmod 0755 "$custom"
chmod 0644 "$custom/key.pem"
cat >"$custom/unbound.conf" <<'EOF'
server:
    interface: 0.0.0.0@443
    interface: 0.0.0.0@853
    https-port: 443
    tls-port: 853
    quic-port: 853
    tls-service-key: /etc/unbound/custom/key.pem
    tls-service-pem: /etc/unbound/custom/cert.pem
    access-control: 0.0.0.0/0 allow
    use-syslog: no
    module-config: "subnetcache validator iterator"
    local-zone: smoke.test. static
    local-data: "smoke.test. A 192.0.2.53"
remote-control:
    control-enable: yes
    control-interface: /run/unbound/control.sock
EOF
docker rm -f "$id" >/dev/null
docker run -d --name "$id" --network "$id" --read-only --cap-drop ALL --no-healthcheck \
  --tmpfs /run/unbound:uid=10001,gid=10001,mode=0700 -v "$custom:/etc/unbound/custom:ro" \
  "$image" -c /etc/unbound/custom/unbound.conf >/dev/null
ip=$(docker inspect --format "{{(index .NetworkSettings.Networks \"$id\").IPAddress}}" "$id")
for _ in $(seq 30); do
  docker exec "$id" unbound-control -c /etc/unbound/custom/unbound.conf status >/dev/null 2>&1 && break
  sleep 1
done
status=$(docker exec "$id" unbound-control -c /etc/unbound/custom/unbound.conf status 2>&1 || true)
grep -q 'is running' <<<"$status" ||
  fail "unbound-control does not reach the server over the unix socket"
# kdig checks no certificate here, since the certificate is self-signed
kdig=$(awk 'NF == 4 && $1 == "FROM" && $3 == "AS" && $4 == "kdig" { print $2 }' "$here/../../ci-image/test.Dockerfile")
if [[ ! "$kdig" =~ ^[a-z0-9]+/[a-z0-9-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]]; then
  fail "ci-image/test.Dockerfile must pin the image of kdig by tag and digest"
fi
docker pull -q "$kdig" >/dev/null
for transport in "+tls 853 DoT" "+https 443 DoH" "+quic 853 DoQ"; do
  read -r flag port name <<<"$transport"
  got=$(docker run --rm --network "$id" --entrypoint kdig "$kdig" @"$ip" -p "$port" "$flag" +short \
    +timeout=5 +retry=2 smoke.test A 2>&1 || true)
  [[ "$got" == "192.0.2.53" ]] || fail "smoke.test A over $name: expected 192.0.2.53, got '$got'"
done

echo "$image: Unbound $version, healthy, validates DNSSEC over TLS forwarders, serves DoT, DoH, DoQ: OK"
