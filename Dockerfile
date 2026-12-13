# syntax=docker/dockerfile:1
# check=skip=InvalidDefaultArgInFrom

# Unbound built from the signed NLnet Labs release on Alpine; unbound.conf makes it a DNS-over-TLS
# forwarder, and a mounted configuration can use every feature of the build.
#
# Every input is pinned in versions.env, which the workflows pass as build arguments:
#   docker buildx build $(sed -n 's/^\([A-Z0-9_]*\)=\(.*\)$/--build-arg \1=\2/p' versions.env) .
# alpine-packages.txt lists every Alpine package of the image with its version, and the build
# fails when the Alpine mirror gives anything else. Its content comes from the packages target:
#   docker buildx build --no-cache --target packages --output type=local,dest=. .
#
# The compile stage runs on the target platform, so each architecture builds on its own runner.

ARG UNBOUND_VERSION=
ARG UNBOUND_SHA256=

# Fingerprint of the NLnet Labs releases signing key G2, which signs every Unbound tarball. The
# key itself is nlnetlabs-signing-key.asc; the build fails when the tarball is signed by any other key.
ARG UNBOUND_SIGNER=231018690C4D903EF419146AA144323DEAACDF45

# curlimages/curl provides curl and BusyBox without a package manager
FROM --platform=$BUILDPLATFORM curlimages/curl:8.23.0@sha256:3fb7e13e5d179a845c97d78204f3f1064d1907037f26a3ebf91710571151fd93 AS fetch
ARG UNBOUND_VERSION
WORKDIR /tmp/dl
RUN set -eu; \
    : "${UNBOUND_VERSION:?}"; \
    tarball="unbound-${UNBOUND_VERSION}.tar.gz"; \
    for f in "${tarball}" "${tarball}.asc"; do \
        curl -fsSL --proto '=https' --tlsv1.2 -o "${f}" "https://nlnetlabs.nl/downloads/unbound/${f}"; \
    done

# Debian ships sqv, the OpenPGP signature verifier of Sequoia that apt uses, so the signature is
# checked without installing anything. This stage only verifies and never reaches the image.
FROM --platform=$BUILDPLATFORM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS verify
ARG UNBOUND_VERSION
ARG UNBOUND_SHA256
ARG UNBOUND_SIGNER
WORKDIR /tmp/dl
COPY nlnetlabs-signing-key.asc /tmp/key.asc
COPY --from=fetch /tmp/dl/ ./
# 1. The tarball must carry a valid signature of the pinned key; sqv prints the fingerprint of
#    the certificate that made it.
# 2. The tarball must match the SHA-256 pinned in versions.env.
RUN set -eu; \
    tarball="unbound-${UNBOUND_VERSION:?}.tar.gz"; \
    signer="$(sqv --keyring /tmp/key.asc --signature-file "${tarball}.asc" "${tarball}")"; \
    if [ "${signer}" != "${UNBOUND_SIGNER:?}" ]; then \
        echo "${tarball} is signed by '${signer}', expected ${UNBOUND_SIGNER}" >&2; exit 1; \
    fi; \
    echo "${UNBOUND_SHA256:?}  ${tarball}" | sha256sum -c --strict; \
    mkdir /src; \
    tar -xzf "${tarball}" -C /src --strip-components=1 --no-same-owner

# The flags of Debian's hardening=+all: fortify, stack protector, stack clash protection, PIE,
# RELRO and BIND_NOW, CET on amd64 and branch protection on arm64. The features match the unbound
# package of Alpine, and every option is named, so a changed default upstream changes nothing.
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS build
ARG TARGETARCH
RUN apk add --no-cache build-base linux-headers openssl-dev libevent-dev expat-dev \
    nghttp2-dev hiredis-dev protobuf-c-dev protobuf-c-compiler
COPY --from=verify /src/ /src/
WORKDIR /src
RUN set -eu; \
    case "${TARGETARCH:?}" in \
        amd64) arch_flags=-fcf-protection ;; \
        arm64) arch_flags=-mbranch-protection=standard ;; \
        *) echo "unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    CFLAGS="-O2 -D_FORTIFY_SOURCE=2 -fstack-protector-strong -fstack-clash-protection ${arch_flags} -Wformat -Werror=format-security" \
    ./configure \
        --prefix=/usr \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --enable-pie \
        --enable-relro-now \
        --disable-rpath \
        --with-libevent \
        --without-pythonmodule \
        --without-pyunbound \
        --without-dynlibmodule \
        --with-libnghttp2 \
        --without-libngtcp2 \
        --with-libhiredis \
        --enable-subnet \
        --enable-dnstap \
        --disable-dnscrypt \
        --enable-cachedb \
        --disable-ipsecmod \
        --disable-ipset \
        --disable-systemd; \
    make -j"$(nproc)" unbound unbound-checkconf unbound-control; \
    for bin in unbound unbound-checkconf unbound-control; do \
        install -D -m 0755 "${bin}" "/out/usr/sbin/${bin}"; \
    done; \
    strip /out/usr/sbin/*; \
    install -D -m 0644 LICENSE /out/usr/share/doc/unbound/LICENSE

# Alpine keeps only the newest version of each package on its mirrors, so the image takes what
# the mirror has on the day of the build, and alpine-packages.txt records exactly that.
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS base
RUN set -eu; \
    apk upgrade --no-cache; \
    apk add --no-cache libssl3 libevent nghttp2-libs hiredis protobuf-c ca-certificates-bundle \
        dnssec-root

FROM base AS package-list
RUN apk info -v | sort > /alpine-packages.txt

FROM scratch AS packages
COPY --from=package-list /alpine-packages.txt /

# Runs as an unprivileged user with no entry in /etc/passwd, and writes nothing to disk, so it
# works on a read-only root with no tmpfs. Docker lets any user bind port 53 inside the container.
FROM base AS runtime
ARG UNBOUND_VERSION
LABEL org.opencontainers.image.title="unbound-docker" \
      org.opencontainers.image.description="Unbound DNS resolver built from the signed NLnet Labs release" \
      org.opencontainers.image.source="https://github.com/staticwire/unbound-docker" \
      org.opencontainers.image.url="https://github.com/staticwire/unbound-docker" \
      org.opencontainers.image.documentation="https://github.com/staticwire/unbound-docker#readme" \
      org.opencontainers.image.version="${UNBOUND_VERSION}" \
      org.opencontainers.image.licenses="BSD-3-Clause"
COPY alpine-packages.txt /tmp/alpine-packages.txt
RUN set -eu; \
    apk info -v | sort > /tmp/installed; \
    if ! diff -u /tmp/alpine-packages.txt /tmp/installed >&2; then \
        echo "the Alpine mirror differs from alpine-packages.txt; rebuild it with --target packages" >&2; \
        exit 1; \
    fi; \
    rm /tmp/alpine-packages.txt /tmp/installed
COPY --from=build /out/ /
COPY unbound.conf /etc/unbound/unbound.conf
RUN unbound-checkconf && unbound -V
USER 10001:10001
EXPOSE 53/udp 53/tcp
# Unbound answers localhost from its built-in local zone, so the check needs no upstream and no
# control channel. BusyBox nslookup can exit 0 on a refused connection, so the answer is checked.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
    CMD busybox nslookup -type=a localhost 127.0.0.1 | grep -qx 'Address: 127.0.0.1'
ENTRYPOINT ["unbound", "-d", "-p"]
