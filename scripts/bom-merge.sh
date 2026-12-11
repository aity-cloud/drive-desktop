#!/bin/sh
set -eu
exec python3 scripts/craft_bom.py --db craft-bom/install.db --shipped craft-bom/appimage-files.txt \
  --name "drive-$CI_PROJECT_NAME" --version "${CI_COMMIT_TAG:-$CI_COMMIT_SHA}" \
  --upstream-tag "$UPSTREAM_TAG" bom.cdx.json
