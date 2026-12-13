#!/usr/bin/env bash
# Lints inside SwiftLint's own image, pinned by digest, so the runner's libraries never matter.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="ghcr.io/realm/swiftlint:0.65.1@sha256:f47e083201e47a136cda5ae847595bfe00226c444ca226fa74fa5dc648a9b057"

docker run --rm --network none --mount "type=bind,source=$ROOT,target=/work,readonly" --workdir /work "$image" \
  lint --strict --no-cache --reporter github-actions-logging
