#!/usr/bin/env bash
# Fetch OPENCODE_MODEL_DEFINITIONS from the published opencode-antigravity-auth
# npm tarball and write modules/home/program/ai/opencode-antigravity-models.json.
#
# Usage:
#   ./modules/home/program/ai/update-opencode-antigravity-models.sh [version|latest]
#
# When no version is given, re-syncs the version currently pinned in
# opencode-antigravity-models.json (or "latest" if the file does not exist).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../../../.." && pwd)"
OUT_FILE="${SCRIPT_DIR}/opencode-antigravity-models.json"
PACKAGE_NAME="opencode-antigravity-auth"
NPM_REGISTRY="${NPM_REGISTRY:-https://registry.npmjs.org}"

# Ensure required tools exist; fall back to repo-pinned nixpkgs via nix shell.
missing_pkgs=()
command -v curl >/dev/null 2>&1 || missing_pkgs+=(nixpkgs#curl)
command -v jq   >/dev/null 2>&1 || missing_pkgs+=(nixpkgs#jq)
command -v tar  >/dev/null 2>&1 || missing_pkgs+=(nixpkgs#gnutar)
command -v node >/dev/null 2>&1 || missing_pkgs+=(nixpkgs#nodejs)

if (( ${#missing_pkgs[@]} > 0 )); then
  if ! command -v nix >/dev/null 2>&1; then
    echo "Missing required tools (${missing_pkgs[*]}) and 'nix' is not available." >&2
    exit 1
  fi
  exec nix shell --inputs-from "${REPO_ROOT}" "${missing_pkgs[@]}" --command "$0" "$@"
fi

if (( $# > 1 )); then
  echo "Usage: $0 [version|latest]" >&2
  exit 1
fi

if (( $# == 1 )); then
  REQUESTED_VERSION="$1"
elif [[ -f "${OUT_FILE}" ]]; then
  REQUESTED_VERSION="$(jq -r '.version // "latest"' "${OUT_FILE}")"
else
  REQUESTED_VERSION="latest"
fi

META_JSON="$(curl -fsSL "${NPM_REGISTRY}/${PACKAGE_NAME}/${REQUESTED_VERSION}")"
RESOLVED_VERSION="$(jq -er '.version' <<<"${META_JSON}")"
TARBALL_URL="$(jq -er '.dist.tarball' <<<"${META_JSON}")"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "${TMP_DIR}"' EXIT

curl -fsSL "${TARBALL_URL}" -o "${TMP_DIR}/pkg.tgz"
tar -xzf "${TMP_DIR}/pkg.tgz" -C "${TMP_DIR}" \
  package/package.json \
  package/dist/src/plugin/config/models.js

TMP_OUT="$(mktemp "${SCRIPT_DIR}/.opencode-antigravity-models.json.XXXXXX")"
trap 'rm -rf -- "${TMP_DIR}" "${TMP_OUT}"' EXIT

PACKAGE_NAME="${PACKAGE_NAME}" \
RESOLVED_VERSION="${RESOLVED_VERSION}" \
MODELS_JS="${TMP_DIR}/package/dist/src/plugin/config/models.js" \
node --input-type=module <<'EOF' > "${TMP_OUT}"
import { pathToFileURL } from "node:url";

const { OPENCODE_MODEL_DEFINITIONS } = await import(
  pathToFileURL(process.env.MODELS_JS).href
);

if (
  !OPENCODE_MODEL_DEFINITIONS ||
  typeof OPENCODE_MODEL_DEFINITIONS !== "object" ||
  Object.keys(OPENCODE_MODEL_DEFINITIONS).length === 0
) {
  throw new Error("OPENCODE_MODEL_DEFINITIONS is missing or empty");
}

const payload = {
  package: process.env.PACKAGE_NAME,
  version: process.env.RESOLVED_VERSION,
  models: OPENCODE_MODEL_DEFINITIONS,
};

process.stdout.write(`${JSON.stringify(payload, null, 2)}\n`);
EOF

mv -- "${TMP_OUT}" "${OUT_FILE}"

MODEL_COUNT="$(jq '.models | length' "${OUT_FILE}")"
echo "Updated ${OUT_FILE} (${PACKAGE_NAME}@${RESOLVED_VERSION}, ${MODEL_COUNT} models)"
