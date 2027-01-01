# Mac App Store lane

Ouro MD has two macOS distribution lanes:

- **Developer ID direct download:** signed, notarized zip for in-app updates plus a DMG for human installs.
- **Mac App Store:** sandboxed, privacy-disclosed package uploaded through App Store Connect, with direct updates disabled because the store owns updates.

The App Store build is intentionally not the same artifact as the direct-download build. The store owns updates, privacy answers, review metadata, and distribution.

The canonical app-local desired state lives in `distribution/apple-distribution.json`.
Use `./scripts/check-apple-distribution-kit.sh` for no-secret CI/readiness checks;
it delegates manifest validation, dry-run planning, and review-prep blocker
artifacts to the shared `ourostack/apple-distribution-kit` CLI through the thin
`scripts/apple-distribution-kit.sh` wrapper.
Before final App Store submission, run
`./scripts/check-apple-distribution-kit.sh --final-submission`; that stricter
mode requires the final screenshot count to satisfy `store.screenshotRequirements`.

## App Store Connect setup

Create or confirm the app record before uploading:

- Name: `Ouro MD`
- Subtitle: `Local Markdown Workspace`
- Bundle ID: `bot.ouro.md`
- SKU: `bot-ouro-md-macos`
- Platform: macOS
- Category: Developer Tools
- Price: Free
- Support URL: `https://github.com/ourostack/ouro-md/issues`
- Marketing URL: `https://ouroboros.bot/ouro-md/`
- Privacy Policy URL: `https://github.com/ourostack/ouro-md/blob/main/PRIVACY.md`

These three were set on the live record (version 0.9.81 and its app info)
through the App Store Connect API on 2026-11-06, when ouro.bot was folded into
ouroboros.bot. No new version was needed. `distribution/apple-distribution.json`
holds the same values, so the next submission's request plan sends them too.

Recommended privacy answers for the App Store build:

- Tracking: no
- Third-party advertising: no
- Analytics/data collection: no by default. `scripts/package-app-store.sh` forces telemetry off unless `OURO_MD_APP_STORE_ENABLE_TELEMETRY=1` is set.
- If telemetry is intentionally enabled later, disclose product-interaction analytics and diagnostics only.
- User accounts: no
- User-generated content/social features: no
- Encryption/export compliance: no non-exempt encryption. App packages set `ITSAppUsesNonExemptEncryption=false`; revisit this if a future networking change adds custom cryptography.

Recommended app/version metadata:

- Primary language: English (U.S.)
- Age rating: 4+
- Content rights: Ouro MD owns or has rights to all included content
- License agreement: Apple's standard license agreement
- Copyright: `Copyright © 2026 Ari Mendelow`
- Promotional text: `Local Markdown workspace for Mac files: folder search, outline, command palette, themes, PDF/HTML export, no account.`
- Description: starts with `Ouro MD is a local Markdown workspace for people who keep real files, not a hosted notes account.`
- Keywords: `markdown,local files,folder search,outline,command palette,pdf,html export,gfm,mac`
- Review notes: use the source-owned `store.reviewNotes` in `distribution/apple-distribution.json`. They should walk reviewers through Shift-Command-O folder opening, File Tree, Outline, Search, Command Palette, theme switching, PDF/HTML export, no account, App Store update behavior, and telemetry-disabled behavior.
- Screenshots: source-owned assets or explicit remote proof URIs live in `store.screenshots`. `store.screenshotRequirements` requires at least four fresh local screenshots showing folder workspace, command palette, search/outline, and themed export/readability before final submit.
- App previews: optional for the first submission.
- Version release notes: use `OuroMDRelease.releaseHighlights` for the submitted version.

Apple-side assets needed before the first upload:

- Certificates:
  - `Apple Distribution: Ari Mendelow (743GT2AJ24)`
  - `3rd Party Mac Developer Installer: Ari Mendelow (743GT2AJ24)`
- App Store Connect API key with access to apps/build upload, saved as an
  `AuthKey_<key-id>.p8` file. Keep the key id and issuer id with the signing
  secrets; do not commit the key file.
- Bundle ID `bot.ouro.md` registered for macOS with sandbox-compatible
  capabilities. The current App Store entitlements are in
  `config/app-store-entitlements.plist`.

## Every version reaches the App Store

Nobody uploads or submits by hand. When a change with a new version merges:

1. **Release** publishes the direct download and tags the commit `v<version>`.
2. **App Store upload** builds and uploads the same version, once CI has passed on that commit, however long that takes.
3. **App Store** sends it to App Review, hourly and after each upload, and it goes live on approval. A version
   already with App Review keeps its place, and the newest one goes after it is live.

If a version doesn't get there, whatever the reason, an issue here says why, and it closes once that version or a newer one is
uploaded. The hourly run opens it, or after 90 minutes for an upload that is still waiting for a machine. A version whose CI
failed is uploaded by itself once CI passes on its commit. An upload that was started and failed isn't tried again by itself,
because its machine is billed: run **App Store upload** on main with `upload=true`. The **App Store upload** status on the
version's commit links the run that uploaded it.

Apple can accept a package and the upload still fail, for example at its time limit. So before an upload that may have been sent is
tried again, and every hour, App Store Connect's list of uploads is read. A version that is complete there counts as uploaded, and
its issue closes. One that failed there, or isn't there 30 minutes after the upload ended, can be tried again. While Apple is still
processing it, or if the list can't be read, nothing builds it again and the issue says why.

A rejection, or anything else Apple refuses, opens an `app-review` issue here that says what to do. How it works:
[the kit's manual](https://github.com/ourostack/apple-distribution-kit/blob/main/docs/manual.md#every-green-build-reaches-the-app-store).

**What's New** comes from `version.whatsNew` in `distribution/app-store/listing.json` when `versionString` beside it is
the version being sent, and otherwise reads "Fixes and improvements." Screenshots and the rest of the listing carry over from the last version.

**To retry a failed upload,** run Actions → **App Store upload** on `main` with `upload` ticked. It takes the newest
version that is published and passed CI. Without it, the run only validates. Apple refuses the same version twice.

**App Store upload** reads these repository secrets:

| Secret | Holds |
|---|---|
| `MAC_APP_STORE_APP_CERTIFICATE_P12_BASE64`, `MAC_APP_STORE_APP_CERTIFICATE_PASSWORD` | the Mac App Distribution identity (`3rd Party Mac Developer Application`) |
| `MAC_INSTALLER_CERTIFICATE_P12_BASE64`, `MAC_INSTALLER_CERTIFICATE_PASSWORD` | the Mac Installer Distribution identity |
| `MAC_APP_STORE_PROVISIONING_PROFILE_BASE64` | the `bot.ouro.md` Mac App Store profile |
| `ASC_API_KEY_ID`, `ASC_API_ISSUER_ID`, `ASC_API_KEY_P8_BASE64` | the App Store Connect API key |

The certificates and profile expire on 2027-07-03. The API key has its own names so the Developer ID
release workflow doesn't pick it up.

## Build package locally

Set the signing identities exposed by Keychain:

```sh
export OURO_APP_STORE_APP_IDENTITY="Apple Distribution: ..."
export OURO_APP_STORE_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: ..."
```

Set App Store Connect auth for validation/upload:

```sh
export APP_STORE_CONNECT_API_KEY_ID="..."
export APP_STORE_CONNECT_API_ISSUER_ID="..."
export APP_STORE_CONNECT_API_KEY_PATH="/path/to/AuthKey_....p8"
```

Alternative auth for local validation/upload:

```sh
export APPLE_ID="..."
export APPLE_APP_SPECIFIC_PASSWORD="..."
```

If the Apple account has multiple providers, also set:

```sh
export APP_STORE_CONNECT_PROVIDER_PUBLIC_ID="..."
```

If App Store Connect requires a provisioning profile:

```sh
export OURO_APP_STORE_PROVISIONING_PROFILE="/path/to/profile.provisionprofile"
```

Check local readiness:

```sh
./scripts/check-apple-distribution-kit.sh
./scripts/package-app-store.sh --readiness
```

Read the current rejected App Store Connect state. With no ids, this command
defaults to the last rejected `0.9.79` version/submission ids for audit
evidence only:

```sh
node scripts/app-store-status.mjs --use-rejected-audit-defaults --json
node scripts/app-store-status.mjs --use-rejected-audit-defaults
```

Generate a dry-run request plan before any App Store Connect mutation:

```sh
node scripts/app-store-request-plan.mjs --selftest --json
node scripts/app-store-request-plan.mjs --json \
  --screenshot store-assets/app-store/01-folder-workspace.png \
  --screenshot store-assets/app-store/02-command-palette.png \
  --screenshot store-assets/app-store/03-search-outline.png \
  --screenshot store-assets/app-store/04-themed-export-readability.png \
  --processed-build-id <processed-build-id> \
  --app-info-id <app-info-id> \
  --review-detail-id <review-detail-id>
```

The planner records blockers and omits review-submission-item/final-submit
requests until local screenshots satisfy `store.screenshotRequirements`.
Created resources such as the target App Store version, version localization,
screenshot set, screenshots, review submission, and review submission item use
captured IDs from earlier create responses; do not pass stale rejected-version
IDs for those resources.

Exercise the mutation executor against a reviewed plan with a fixture transport
only:

```sh
node scripts/app-store-apply-plan.mjs --mode apply \
  --plan <reviewed-plan.json> \
  --transport-fixture <fixture-transport.json> \
  --artifact-dir <artifact-dir> \
  --json
```

The executor intentionally has no live App Store Connect transport until its
review gate has passed.

For a new target version, pass the reviewed App Store version and review
submission ids from the dry-run/apply artifact. Live submission status reads
without explicit ids fail fast to avoid accidentally reusing stale rejected ids:

```sh
node scripts/app-store-status.mjs --json \
  --version-id <app-store-version-id> \
  --review-submission-id <review-submission-id>
```

Check final submission readiness after screenshots are generated and declared:

```sh
./scripts/check-apple-distribution-kit.sh --final-submission
```

Build the package:

```sh
./scripts/package-app-store.sh
```

Validate without upload:

```sh
APP_STORE_CONNECT_API_KEY_ID=... \
APP_STORE_CONNECT_API_ISSUER_ID=... \
APP_STORE_CONNECT_API_KEY_PATH=/path/to/AuthKey_....p8 \
./scripts/package-app-store.sh --validate
```

Upload after validation:

```sh
APP_STORE_CONNECT_API_KEY_ID=... \
APP_STORE_CONNECT_API_ISSUER_ID=... \
APP_STORE_CONNECT_API_KEY_PATH=/path/to/AuthKey_....p8 \
./scripts/package-app-store.sh --upload
```

The package lands at `dist/app-store/Ouro-MD-<version>-app-store.pkg`.

## Behavior differences

The App Store package sets `OuroMDDistributionChannel=app-store` in `Info.plist`.
That disables direct GitHub update checks and hides the direct-update menu items.
Telemetry is off by default for App Store packages. To intentionally ship
telemetry later, set `OURO_MD_APP_STORE_ENABLE_TELEMETRY=1` plus the PostHog
key/host env and update the App Store privacy answers before uploading.
The sandbox entitlement file grants user-selected file/folder read-write access
and network client access so a telemetry-enabled build can reach the disclosed
analytics endpoint without changing entitlements.

The direct-download package keeps `OuroMDDistributionChannel=developer-id`, includes the direct updater, and may include anonymous telemetry when release secrets configure it.
