#!/bin/bash
# Shared helpers for ci/ensure-tier.sh and ci/ensure-seed.sh.

# Registry uploads occasionally stall and fail: retry them. podman push in the runner's podman has no --retry.
push_retry() { local i; for i in 1 2 3; do podman push "$@" && return 0; echo "push failed (attempt $i)" >&2; sleep 15; done; return 1; }

# sha256 (first 16 hex) of stdin
fp() { sha256sum | cut -c1-16; }

# label <image> <label>: value of an image label, empty when absent
label() { podman image inspect --format "{{ index .Labels \"$2\" }}" "$1" 2>/dev/null | grep -v '^<no value>$' || true; }

# repo_digest <image>: name@sha256:... of a pulled or pushed image
repo_digest() { podman image inspect --format '{{ index .RepoDigests 0 }}' "$1"; }

# Write key=value to the step output
emit() { echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/stdout}"; }
