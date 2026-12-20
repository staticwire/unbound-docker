# check=skip=InvalidDefaultArgInFrom

# Unbound built from the signed NLnet Labs release on Alpine; unbound.conf makes it a DNS-over-TLS
# forwarder, and a mounted configuration can use every feature of the build.
#
# Every input is pinned in versions.env, which the workflows pass as build arguments:
#   docker buildx build $(sed -n 's/^\([A-Z0-9_]*\)=\(.*\)$/--build-arg \1=\2/p' versions.env) .
# alpine-packages/<arch>.txt lists every Alpine package of the image on that architecture with its
# version, and the build fails when the Alpine mirror gives anything else. The packages target
# writes the file of the platform it builds for:
#   docker buildx build --no-cache --platform linux/amd64 --target packages --output type=local,dest=. .
#
# The compile stage runs on the target platform, so each architecture builds on its own runner.

ARG UNBOUND_VERSION=
ARG UNBOUND_SHA256=

# Fingerprint of the NLnet Labs releases signing key G2, which signs every Unbound tarball. The
# key itself is nlnetlabs-signing-key.asc; the build fails when the tarball is signed by any other key.
ARG UNBOUND_SIGNER=231018690C4D903EF419146AA144323DEAACDF45

ARG NGTCP2_VERSION=
ARG NGTCP2_SHA256=
# Primary key of Tatsuhiro Tsujikawa, whose signing subkey signs every ngtcp2 release; the key is
# ngtcp2-signing-key.asc
ARG NGTCP2_SIGNER=F4F3B91474D1EB29889BD0EF7E8403D5D673C366

# curlimages/curl provides curl and BusyBox without a package manager
FROM --platform=$BUILDPLATFORM curlimages/curl:8.23.0@sha256:3fb7e13e5d179a845c97d78204f3f1064d1907037f26a3ebf91710571151fd93 AS fetch
ARG UNBOUND_VERSION
ARG NGTCP2_VERSION
WORKDIR /tmp/dl
RUN set -eu; \
    : "${UNBOUND_VERSION:?}" "${NGTCP2_VERSION:?}"; \
    tarball="unbound-${UNBOUND_VERSION}.tar.gz"; \
    for f in "${tarball}" "${tarball}.asc"; do \
        curl -fsSL --proto '=https' --tlsv1.2 -o "${f}" "https://nlnetlabs.nl/downloads/unbound/${f}"; \
    done; \
    mkdir /tmp/ngtcp2; \
    tarball="ngtcp2-${NGTCP2_VERSION}.tar.gz"; \
    for f in "${tarball}" "${tarball}.asc"; do \
        curl -fsSL --proto '=https' --tlsv1.2 -o "/tmp/ngtcp2/${f}" \
            "https://github.com/ngtcp2/ngtcp2/releases/download/v${NGTCP2_VERSION}/${f}"; \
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

# The primary key of the ngtcp2 signer is DSA-1024 with SHA-1 self-signatures, which sqv rejects,
# so GnuPG checks this signature; the pinned SHA-256 holds either way.
FROM --platform=$BUILDPLATFORM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS verify-ngtcp2
ARG NGTCP2_VERSION
ARG NGTCP2_SHA256
ARG NGTCP2_SIGNER
RUN apk add --no-cache gnupg gpgv
WORKDIR /tmp/dl
COPY ngtcp2-signing-key.asc /tmp/key.asc
COPY --from=fetch /tmp/ngtcp2/ ./
# gpgv starts no gpg-agent, which would outlive the step and keep it from finishing. VALIDSIG ends
# with the fingerprint of the primary key whose subkey made the signature.
RUN set -eu; \
    tarball="ngtcp2-${NGTCP2_VERSION:?}.tar.gz"; \
    gpg --dearmor < /tmp/key.asc > /tmp/key.gpg; \
    gpgv --keyring /tmp/key.gpg --status-fd 1 "${tarball}.asc" "${tarball}" > /tmp/status 2>/dev/null || true; \
    if ! grep -qE "^\[GNUPG:\] VALIDSIG [0-9A-F]{40} .* ${NGTCP2_SIGNER:?}\$" /tmp/status; then \
        cat /tmp/status >&2; echo "${tarball} has no valid signature of ${NGTCP2_SIGNER}" >&2; exit 1; \
    fi; \
    echo "${NGTCP2_SHA256:?}  ${tarball}" | sha256sum -c; \
    mkdir /src; \
    tar -xzf "${tarball}" -C /src --strip-components=1 --no-same-owner

# The flags of Debian's hardening=+all: fortify, stack protector, stack clash protection, PIE,
# RELRO, BIND_NOW, CET on amd64 and PAC with BTI on arm64. musl carries no CET or BTI marking, so
# of these three only PAC works, on CPUs that have it. The features match the unbound package of
# Alpine plus DNSCrypt, ipset, and DNS-over-QUIC through ngtcp2 on the QUIC API of OpenSSL 3.5,
# which Alpine does not build. Every option is named, so changed defaults upstream change nothing.
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS build
ARG TARGETARCH
RUN apk add --no-cache build-base linux-headers pkgconf openssl-dev libevent-dev expat-dev \
    nghttp2-dev hiredis-dev protobuf-c-dev protobuf-c-compiler libsodium-dev libmnl-dev
COPY --from=verify /src/ /src/
COPY --from=verify-ngtcp2 /src/ /ngtcp2/
RUN set -eu; \
    case "${TARGETARCH:?}" in \
        amd64) arch_flags=-fcf-protection ;; \
        arm64) arch_flags=-mbranch-protection=standard ;; \
        *) echo "unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    echo "-O2 -D_FORTIFY_SOURCE=2 -fstack-protector-strong -fstack-clash-protection ${arch_flags} -Wformat -Werror=format-security" > /tmp/cflags
# ngtcp2 goes to /usr of this stage, where the configure script of Unbound finds it
WORKDIR /ngtcp2
RUN set -eu; \
    CFLAGS="$(cat /tmp/cflags)" LDFLAGS="-Wl,-z,relro,-z,now" \
    ./configure \
        --prefix=/usr \
        --enable-lib-only \
        --disable-static \
        --with-openssl \
        --without-gnutls \
        --without-boringssl \
        --without-picotls \
        --without-wolfssl \
        --without-libnghttp3 \
        --without-libev \
        --without-jemalloc; \
    make -j"$(nproc)"; \
    make install; \
    test -e /usr/lib/libngtcp2_crypto_ossl.so; \
    install -d /out/usr/lib; \
    cp -P /usr/lib/libngtcp2.so.* /usr/lib/libngtcp2_crypto_ossl.so.* /out/usr/lib/; \
    strip --strip-unneeded /out/usr/lib/libngtcp2*.so.*.*; \
    install -D -m 0644 COPYING /out/usr/share/doc/ngtcp2/COPYING
# The empty user and chroot defaults let any configuration run as an unprivileged user
WORKDIR /src
RUN set -eu; \
    CFLAGS="$(cat /tmp/cflags)" \
    ./configure \
        --prefix=/usr \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --with-username= \
        --with-chroot-dir= \
        --enable-pie \
        --enable-relro-now \
        --disable-rpath \
        --with-libevent \
        --without-pythonmodule \
        --without-pyunbound \
        --without-dynlibmodule \
        --with-libnghttp2 \
        --with-libngtcp2=/usr \
        --with-libhiredis \
        --enable-subnet \
        --enable-dnstap \
        --enable-dnscrypt \
        --enable-cachedb \
        --enable-ipset \
        --disable-ipsecmod \
        --disable-systemd; \
    make -j"$(nproc)" unbound unbound-checkconf unbound-control; \
    for bin in unbound unbound-checkconf unbound-control; do \
        install -D -m 0755 "${bin}" "/out/usr/sbin/${bin}"; \
    done; \
    strip /out/usr/sbin/*; \
    install -D -m 0644 LICENSE /out/usr/share/doc/unbound/LICENSE
# The compiler and headers that built the binaries, with their versions
RUN install -d /out/usr/share/doc/unbound-docker && \
    apk info -v | sort > /out/usr/share/doc/unbound-docker/build-packages.txt

# Alpine keeps only the newest version of each package on its mirrors and builds each architecture
# on its own schedule, so alpine-packages/<arch>.txt records what the mirror has for that architecture.
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS base
RUN set -eu; \
    apk upgrade --no-cache; \
    apk add --no-cache libssl3 libevent nghttp2-libs hiredis protobuf-c libsodium libmnl \
        ca-certificates-bundle dnssec-root

FROM base AS package-list
ARG TARGETARCH
RUN install -d /alpine-packages && apk info -v | sort > "/alpine-packages/${TARGETARCH:?}.txt"

FROM scratch AS packages
COPY --from=package-list /alpine-packages/ /alpine-packages/

# Runs as an unprivileged user with no entry in /etc/passwd and writes only to /dev/shm, so it
# works on a read-only root. Docker lets any user bind port 53 inside the container.
FROM base AS runtime
ARG UNBOUND_VERSION
ARG NGTCP2_VERSION
ARG TARGETARCH
LABEL org.opencontainers.image.title="unbound-docker" \
      org.opencontainers.image.description="Unbound DNS resolver built from the signed NLnet Labs release" \
      org.opencontainers.image.source="https://github.com/staticwire/unbound-docker" \
      org.opencontainers.image.url="https://github.com/staticwire/unbound-docker" \
      org.opencontainers.image.documentation="https://github.com/staticwire/unbound-docker#readme" \
      org.opencontainers.image.version="${UNBOUND_VERSION}" \
      org.opencontainers.image.licenses="BSD-3-Clause" \
      io.github.staticwire.unbound-docker.unbound.version="${UNBOUND_VERSION}" \
      io.github.staticwire.unbound-docker.ngtcp2.version="${NGTCP2_VERSION}"
COPY alpine-packages/${TARGETARCH}.txt /tmp/alpine-packages.txt
RUN set -eu; \
    apk info -v | sort > /tmp/installed; \
    if ! diff -u /tmp/alpine-packages.txt /tmp/installed >&2; then \
        echo "the Alpine mirror differs from alpine-packages/${TARGETARCH}.txt; rebuild it with --target packages" >&2; \
        exit 1; \
    fi; \
    rm /tmp/alpine-packages.txt /tmp/installed
COPY --from=build /out/ /
COPY unbound.conf /etc/unbound/unbound.conf
COPY --chmod=0755 docker-entrypoint.sh /usr/local/bin/docker-entrypoint
RUN unbound-checkconf && unbound -V
USER 10001:10001
EXPOSE 53/udp 53/tcp
# Unbound answers localhost from its built-in local zone, so the check needs no upstream and no
# control channel. BusyBox nslookup can exit 0 on a refused connection, so the answer is checked.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
    CMD busybox nslookup -type=a localhost 127.0.0.1 | grep -qx 'Address: 127.0.0.1'
ENTRYPOINT ["docker-entrypoint"]
