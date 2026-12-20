# BuildKit for the docker-container builder of the push jobs. No job builds this file; Dependabot
# updates the pin.
FROM moby/buildkit:v0.35.2@sha256:806a47f64ca083ba5729962932a9a5221cce2caf09948e20e671161835091f0c AS buildkit
