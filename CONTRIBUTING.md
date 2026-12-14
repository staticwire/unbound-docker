# Contributing to unbound-docker

## Pull requests

Open an issue first for anything beyond a small fix. PR titles follow Conventional Commits. The checks `lint`, `zizmor`, `image (amd64)`, `image (arm64)` and CodeQL must pass.

## Checks

```sh
actionlint
shellcheck docker-entrypoint.sh .github/scripts/*.sh
zizmor --offline --pedantic .
docker buildx build --check $(sed -n 's/^\([A-Z0-9_]*\)=\(.*\)$/--build-arg \1=\2/p' versions.env) .
.github/scripts/smoke-test.sh build linux/amd64
```

## Conventions

- Changes to the behavior of the image come with a check in `.github/scripts/smoke-test.sh`.
- Scripts pass shellcheck.
- GitHub Actions are pinned by commit SHA and container images by digest.

## Reporting bugs

Open an issue. Security issues go through `SECURITY.md`.
