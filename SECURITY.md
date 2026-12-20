# Security Policy

## Supported versions

Only the newest published tag and `latest` are supported. Version tags are published once and never rebuilt; a fix in this repository or in Alpine reaches users as a new revision tag (`<version>-r<N>`), or with the next Unbound release.

## Reporting a vulnerability

Report vulnerabilities privately through GitHub's Private Vulnerability Reporting. Do not open public issues for security bugs.

1. Open <https://github.com/staticwire/unbound-docker/security/advisories/new>.
2. Fill in the advisory form: affected tags or digests, reproduction steps, impact, and any suggested mitigation.
3. Attach proof-of-concept material to the draft advisory instead of linking to external services.
4. Submit. The advisory stays private between you and the maintainer until it is published.

Reports of vulnerabilities found with AI tools are accepted only with a reproduction that the reporter ran.

Expect an acknowledgment within 7 days. The project has one maintainer, and there is no SLA for triage, fix or disclosure after the acknowledgment.

## Scope

In scope:

- `Dockerfile`: any way to build an image from an Unbound or ngtcp2 source tarball that does not carry a valid signature of its pinned key and the SHA-256 that `versions.env` pins, or with Alpine packages other than those `alpine-packages/<arch>.txt` lists for its architecture.
- `unbound.conf` and `docker-entrypoint.sh`: any way for a client on a network the configuration does not allow to query the resolver, or for an upstream answer to pass without DNSSEC validation or without TLS to the forwarder.
- `.github/scripts/`: any way for an upstream release to put an unexpected value into `versions.env`, a tag or a build argument.
- `.github/workflows/`: anything that lets a third party push, re-tag, attest or sign an image of `ghcr.io/staticwire/unbound-docker` or `docker.io/staticwire/unbound`, or leaks a token of the workflows.
- Provenance, SBOM and signature: anything that makes `cosign verify` or `gh attestation verify` accept an image this repository did not build.

Out of scope:

- Vulnerabilities in Unbound itself. Report them to [NLnet Labs](https://nlnetlabs.nl/security-report/).
- Vulnerabilities in Alpine packages. They belong to Alpine Linux, whose [security tracker](https://security.alpinelinux.org/) lists them; the daily update brings their fixes into a new revision tag.
- Issues in third-party GitHub Actions or base images. Report them to their maintainers; this repository pins every action by commit SHA and every image by digest.
