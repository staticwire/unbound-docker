# unbound-docker

[Unbound](https://nlnetlabs.nl/projects/unbound/about/) container images built from the signed NLnet Labs release on Alpine, for amd64 and arm64.

Registries: `ghcr.io/staticwire/unbound-docker`, `docker.io/staticwire/unbound`.

Not affiliated with NLnet Labs.

## Default configuration

The shipped [`unbound.conf`](unbound.conf) makes the image a DNS-over-TLS forwarder:

- Queries go to Cloudflare, Google and the unfiltered service of Quad9 (`9.9.9.10`) over TLS on port 853, with the certificate name checked.
- Unbound validates DNSSEC itself, with the root keys of the Alpine package `dnssec-root`.
- It listens on port 53 and answers localhost and the private ranges `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10`, `fc00::/7` and `fe80::/10`.
- Expired cache entries answer while the upstreams are unreachable (RFC 8767).
- The entrypoint gives Unbound one thread per CPU the container may use, as `--cpus` and `--cpuset-cpus` set it. It turns on IPv6 only when the kernel has it, so hosts booted with `ipv6.disable=1` get IPv4 alone.

## Usage

```sh
docker network create --subnet 172.30.53.0/24 dns
docker run -d --name unbound --restart unless-stopped \
  --read-only --cap-drop ALL \
  --network dns --ip 172.30.53.53 \
  staticwire/unbound
```

Other containers on the network use it with `--dns 172.30.53.53`. The image runs as uid 10001, writes only to `/dev/shm` and needs no capability.

## Own configuration

Mount a configuration and pass its path; the entrypoint runs it with `unbound -d -p` as it is:

```sh
docker run -d --read-only --cap-drop ALL \
  -v "$PWD/unbound.conf:/etc/unbound/custom.conf:ro" \
  staticwire/unbound -c /etc/unbound/custom.conf
```

Unbound in this image switches no user and does no chroot unless the configuration asks for it. Own configurations need three lines that Unbound does not default to:

- `use-syslog: no` for logs, since the image has no syslog daemon.
- `trust-anchor-file: /usr/share/dnssec-root/trusted-key.key` for DNSSEC validation.
- `num-threads` for more than one thread.

The build has the features of the Alpine `unbound` package plus DNS-over-QUIC, DNSCrypt and ipset, all off until a configuration turns them on:

| Feature | Setting |
| --- | --- |
| Recursive resolver | no `forward-zone` |
| DNS-over-TLS for clients | `tls-port`, `tls-service-key`, `tls-service-pem` |
| DNS-over-HTTPS for clients | `https-port`, `tls-service-key`, `tls-service-pem` |
| DNS-over-QUIC for clients | `quic-port`, `tls-service-key`, `tls-service-pem` |
| DNSCrypt for clients | `dnscrypt:` section |
| dnstap | `dnstap:` section |
| EDNS Client Subnet | `subnetcache` in `module-config` |
| Redis cache | `cachedb` in `module-config`, `cachedb:` section |
| Addresses of answers into ipset | `module-config: "validator ipset iterator"`, `ipset:` section |
| `unbound-control` | `remote-control:` section |

Unbound speaks DNS-over-TLS to upstreams, not DNS-over-HTTPS, DNS-over-QUIC or DNSCrypt. DNS-over-QUIC runs on ngtcp2 with the QUIC API of OpenSSL 3.5, which ngtcp2 marks as experimental. The build has no Python module or `unbound-anchor`.

The ipset module adds addresses to sets that already exist in the network namespace of the container. Sets of the host need `--network host --user 0 --cap-add NET_ADMIN`.

`unbound-control` on a unix socket needs a writable directory, and the socket file permissions decide who can use it:

```yaml
remote-control:
    control-enable: yes
    control-interface: /run/unbound/control.sock
```

```sh
docker run ... --tmpfs /run/unbound:uid=10001,gid=10001,mode=0700 ...
docker exec <container> unbound-control -c /etc/unbound/custom.conf status
```

## Limits

- The health check asks `127.0.0.1:53` for `localhost`. Configurations that do not listen there leave the container unhealthy; run them with `--no-healthcheck` or set `--health-cmd`.
- Docker passes connections to a published port that arrive over IPv6 through its userland proxy, and Unbound sees them from the bridge gateway, which `access-control` allows. Publish port 53 on an IPv4 address of the host: `-p 192.168.1.2:53:53/udp -p 192.168.1.2:53:53/tcp`.
- IPv6 clients with global addresses get REFUSED until an `access-control` line allows their prefix.
- With `--network host` the host's `net.ipv4.ip_unprivileged_port_start` applies, 1024 by default, so uid 10001 cannot bind port 53. Use a port above 1024 or `--user 0 --cap-add NET_BIND_SERVICE`. Every host of the allowed ranges that reaches the host's interfaces can then query it.
- `trust-anchor-file` is only read. Root key changes reach the image through new `dnssec-root` packages and a new revision tag. `auto-trust-anchor-file` needs a writable volume.

## Tags

- `<version>` is the image of an Unbound release, published once and never rebuilt.
- Rebuilds with newer Alpine packages or build files for the same Unbound get `<version>-r2`, `-r3`, ...
- `latest` follows the newest image.

Pin a digest to keep an image fixed. Alpine fixes reach `latest` and the newest `-rN`, never an older tag. Every day the update workflow proposes new Unbound and ngtcp2 releases and Alpine packages in pull requests that CI tests on both architectures before they merge.

## Verify

With cosign 3 or newer:

```sh
cosign verify staticwire/unbound@<digest> \
  --certificate-identity https://github.com/staticwire/unbound-docker/.github/workflows/build-image.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Provenance (SLSA Build Level 3) and SBOM:

```sh
gh attestation verify oci://ghcr.io/staticwire/unbound-docker@<digest> --repo staticwire/unbound-docker \
  --signer-workflow staticwire/unbound-docker/.github/workflows/build-image.yml \
  --source-ref refs/heads/main --deny-self-hosted-runners
```

The SBOM lists the Alpine packages and the Unbound and ngtcp2 releases. `/usr/share/doc/unbound-docker/build-packages.txt` in the image lists the Alpine packages that built it.

## License

This repository is MIT. The images contain Unbound (BSD-3-Clause, `/usr/share/doc/unbound/LICENSE`), ngtcp2 (MIT, `/usr/share/doc/ngtcp2/COPYING`) and Alpine packages under their own licenses.
