# unbound-docker

<!-- Glyph of the OpenSSF badge: assets/openssf-glyph.svg, shield-check-16 of Octicons (https://github.com/primer/octicons), MIT License in assets/octicons-LICENSE -->
<p>
  <a href="https://github.com/staticwire/unbound-docker/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/staticwire/unbound-docker/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/staticwire/unbound-docker/actions/workflows/publish.yml"><img alt="Publish" src="https://github.com/staticwire/unbound-docker/actions/workflows/publish.yml/badge.svg"></a>
  <a href="https://hub.docker.com/r/staticwire/unbound"><img alt="Docker Hub pulls" src="https://img.shields.io/docker/pulls/staticwire/unbound?label=Docker%20Hub&amp;logo=docker&amp;logoColor=white"></a>
  <br>
  <a href="https://www.bestpractices.dev/projects/18177"><img alt="OpenSSF Best Practices" src="https://img.shields.io/cii/level/18177?label=OpenSSF&amp;logo=data:image/svg%2bxml;base64,PHN2ZyBmaWxsPSIjZmZmZmZmIiB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxNiIgaGVpZ2h0PSIxNiIgdmlld0JveD0iMCAwIDE2IDE2Ij48cGF0aCBkPSJtOC41MzMuMTMzIDUuMjUgMS42OEExLjc1IDEuNzUgMCAwIDEgMTUgMy40OFY3YzAgMS41NjYtLjMyIDMuMTgyLTEuMzAzIDQuNjgyLS45ODMgMS40OTgtMi41ODUgMi44MTMtNS4wMzIgMy44NTVhMS42OTcgMS42OTcgMCAwIDEtMS4zMyAwYy0yLjQ0Ny0xLjA0Mi00LjA0OS0yLjM1Ny01LjAzMi0zLjg1NUMxLjMyIDEwLjE4MiAxIDguNTY2IDEgN1YzLjQ4YTEuNzUgMS43NSAwIDAgMSAxLjIxNy0xLjY2N2w1LjI1LTEuNjhhMS43NDggMS43NDggMCAwIDEgMS4wNjYgMFptLS42MSAxLjQyOS4wMDEuMDAxLTUuMjUgMS42OGEuMjUxLjI1MSAwIDAgMC0uMTc0LjIzN1Y3YzAgMS4zNi4yNzUgMi42NjYgMS4wNTcgMy44NTkuNzg0IDEuMTk0IDIuMTIxIDIuMzQyIDQuMzY2IDMuMjk4YS4xOTYuMTk2IDAgMCAwIC4xNTQgMGMyLjI0NS0uOTU3IDMuNTgyLTIuMTAzIDQuMzY2LTMuMjk3QzEzLjIyNSA5LjY2NiAxMy41IDguMzU4IDEzLjUgN1YzLjQ4YS4yNS4yNSAwIDAgMC0uMTc0LS4yMzhsLTUuMjUtMS42OGEuMjUuMjUgMCAwIDAtLjE1MyAwWk0xMS4yOCA2LjI4bC0zLjUgMy41YS43NS43NSAwIDAgMS0xLjA2IDBsLTEuNS0xLjVhLjc0OS43NDkgMCAwIDEgLjMyNi0xLjI3NS43NDkuNzQ5IDAgMCAxIC43MzQuMjE1bC45Ny45NyAyLjk3LTIuOTdhLjc1MS43NTEgMCAwIDEgMS4wNDIuMDE4Ljc1MS43NTEgMCAwIDEgLjAxOCAxLjA0MloiLz48L3N2Zz4="></a>
  <a href="#verify"><img alt="SLSA level 3" src="https://slsa.dev/images/gh-badge-level3.svg"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-teal?logo=opensourceinitiative&amp;logoColor=white"></a>
</p>

[Unbound](https://nlnetlabs.nl/projects/unbound/about/) container images built from the signed NLnet Labs release on Alpine, for amd64 and arm64.

Registries: `ghcr.io/staticwire/unbound-docker`, `docker.io/staticwire/unbound`.

Not affiliated with NLnet Labs.

## Default configuration

The shipped [`unbound.conf`](unbound.conf) makes the image a DNS-over-TLS forwarder:

- Queries go over TLS to Cloudflare, Google and unfiltered Quad9.
- Unbound validates DNSSEC itself.
- It listens on port 53 and answers localhost and the private ranges `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10`, `fc00::/7` and `fe80::/10`.
- Expired cache entries answer while the upstreams are unreachable.
- It runs one thread per CPU the container may use, and IPv6 only when the kernel has it.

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

Mount a configuration and pass its path:

```sh
docker run -d --read-only --cap-drop ALL \
  -v "$PWD/unbound.conf:/etc/unbound/custom.conf:ro" \
  staticwire/unbound -c /etc/unbound/custom.conf
```

Own configurations need these lines:

- `use-syslog: no` for logs.
- `trust-anchor-file: /usr/share/dnssec-root/trusted-key.key` for DNSSEC validation.
- `num-threads` for more than one thread.

Features that a configuration turns on:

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

The ipset sets must exist beforehand. Sets of the host need `--network host --user 0 --cap-add NET_ADMIN`.

`unbound-control` on a unix socket needs a writable directory:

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

- The health check queries `127.0.0.1:53`. Configurations that do not listen there need `--no-healthcheck` or their own `--health-cmd`.
- Docker passes IPv6 clients of a published port through its proxy, and Unbound sees them from the bridge gateway, which `access-control` allows. Publish port 53 on an IPv4 address of the host: `-p 192.168.1.2:53:53/udp -p 192.168.1.2:53:53/tcp`.
- IPv6 clients with global addresses get REFUSED until an `access-control` line allows their prefix.
- With `--network host`, uid 10001 cannot bind port 53. Use a port above 1024 or `--user 0 --cap-add NET_BIND_SERVICE`.
- Root key changes come with new image tags. `auto-trust-anchor-file` needs a writable volume.

## Tags

- `<version>` is the image of an Unbound release, published once and never rebuilt.
- Rebuilds for the same Unbound get `<version>-r2`, `-r3`, ...
- `latest` follows the newest image.

The label `org.opencontainers.image.version` holds the tag, and `io.github.staticwire.unbound-docker.unbound.version` and `io.github.staticwire.unbound-docker.ngtcp2.version` hold the releases inside:

```sh
docker inspect -f '{{json .Config.Labels}}' unbound
```

Alpine fixes reach `latest` and the newest `-rN`, never an older tag.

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

## License

This repository is MIT. The images contain Unbound (BSD-3-Clause), ngtcp2 (MIT) and Alpine packages under their own licenses.
