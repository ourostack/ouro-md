#!/usr/bin/env bash
#
# Verifies Ouro MD's Apple distribution contract without requiring signing
# secrets. Secret-backed release jobs can run the same wrapper with apply-mode
# credentials, but CI should always be able to validate the manifest/plan shape.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
  echo "error: $*" >&2
  exit 1
}

wrapper="scripts/apple-distribution-kit.sh"
manifest="distribution/apple-distribution.json"
artifact_dir="${APPLE_DISTRIBUTION_ARTIFACT_DIR:-.build/apple-distribution-kit}"
review_artifact="$artifact_dir/app-store-review-prep.json"
final_submission=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --final-submission)
      final_submission=1
      shift
      ;;
    *)
      fail "unknown argument: $1"
      ;;
  esac
done

[[ -x "$wrapper" ]] || fail "missing thin wrapper: $wrapper"
[[ -f "$manifest" ]] || fail "missing canonical manifest: $manifest"

source_version="$(./scripts/verify-release-version.sh --print)"
manifest_version="$(
  node -e "const m = JSON.parse(require('fs').readFileSync('$manifest', 'utf8')); const c = m.channels.find((channel) => channel.id === 'mac-app-store'); console.log(c?.store?.version ?? '');"
)"
[[ "$manifest_version" == "$source_version" ]] \
  || fail "manifest mac-app-store version $manifest_version does not match OuroMDRelease.version $source_version"

metadata_args=(--manifest "$manifest")
if [[ "$final_submission" == 1 ]]; then
  metadata_args+=(--final-screenshots)
fi
node scripts/check-app-store-metadata.mjs "${metadata_args[@]}"

if ! grep -Eq 'apple-distribution-kit|apple-distribution-kit/dist/cli\.js' "$wrapper"; then
  fail "$wrapper must delegate to the shared apple-distribution-kit"
fi

secret_files="$(
  git ls-files -c -o --exclude-standard \
    | grep -E '(^|/)(AuthKey_[A-Za-z0-9]+\.p8|[^/]+\.(p8|p12|mobileprovision|provisionprofile|cer))$' \
    || true
)"
if [[ -n "$secret_files" ]]; then
  echo "$secret_files" >&2
  fail "Apple signing credentials/profiles must not be committed or staged in this repo"
fi

# The kinds package-app-store.sh refuses to package, so a key is caught on a pull request that builds no package too.
private_key_pattern='-----BEGIN (RSA |EC |OPENSSH )?''PRIVATE KEY-----'
if git grep -nE -- "$private_key_pattern" -- . ':!docs' ':!README.md' >/tmp/ouro-md-apple-secret-scan.txt; then
  cat /tmp/ouro-md-apple-secret-scan.txt >&2
  fail "private key material must not be committed"
fi

mkdir -p "$artifact_dir"
"$wrapper" manifest validate --manifest "$manifest" --json >"$artifact_dir/manifest-validation.json"
"$wrapper" plan --manifest "$manifest" --json >"$artifact_dir/distribution-plan.json"
"$wrapper" store review-plan \
  --manifest "$manifest" \
  --channel mac-app-store \
  --artifact "$review_artifact" \
  --json >"$artifact_dir/app-store-review-prep.stdout.json"

[[ -s "$review_artifact" ]] || fail "review-prep artifact was not written: $review_artifact"
python3 <<'PY'
from pathlib import Path

package_script = Path("scripts/package-app-store.sh").read_text(encoding="utf-8")
for needle in (
    "./scripts/apple-distribution-kit.sh xcode run",
    "--kind codesign",
    "--kind productbuild",
    "--kind altool-validate",
    "--kind altool-upload",
):
    if needle not in package_script:
        raise SystemExit(f"scripts/package-app-store.sh must delegate {needle!r} through apple-distribution-kit")
for forbidden in (
    "codesign --force",
    "productbuild --component",
    "xcrun altool --validate-app",
    "xcrun altool --upload-package",
):
    if forbidden in package_script:
        raise SystemExit(f"scripts/package-app-store.sh must not bypass apple-distribution-kit with {forbidden!r}")
PY
# Plan each packaging command with the flags package-app-store.sh passes. A kit that stops accepting one fails here,
# on a pull request, instead of in the App Store upload.
dry_run() { "$wrapper" xcode run --mode dry-run "$@" >/dev/null || fail "the kit refused: xcode run $*"; }
asc_auth=(--api-key KEYID --api-issuer ISSUER --p8-file-path /tmp/AuthKey_KEYID.p8 --provider-public-id PROVIDER)
dry_run --kind codesign --identity "Example App" --path OuroMD.app --entitlements config/app-store-entitlements.plist
dry_run --kind productbuild --identity "Example Installer" --component OuroMD.app --install-location /Applications --output OuroMD.pkg
dry_run --kind altool-validate --package-path OuroMD.pkg "${asc_auth[@]}"
dry_run --kind altool-upload --package-path OuroMD.pkg "${asc_auth[@]}"

./scripts/check-shell-boundary.sh

echo "apple distribution kit contract ok"
