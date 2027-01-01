#!/usr/bin/env python3
"""Says whether a change needs GitHub's Macs. ci.yml asks it on every run and reads `mac=true` or `mac=false`.

    git diff --name-only --no-renames <base> <head> | python3 -I scripts/needs-mac.py
    python3 -I scripts/needs-mac.py --selftest

A change skips the Macs only when every file in it is listed here, so a new kind of file gets the full checks until
somebody adds it. List a file only if no Swift code, Swift test, build script or release step reads it, or if a check
that runs on Linux covers what they read. ci.yml's "Swift tests" job says which those are.
"""
import re
import sys

NO_MAC = [re.compile(pattern) for pattern in (
    r"[^/]+\.md",  # README's version line is read by verify-release-version.sh, which runs on Linux too
    r"docs/.+\.(md|png)",
    r"LICENSE|NOTICE",
    r"\.agents/.+",
    r"\.github/ISSUE_TEMPLATE/.+",
    # These never build or release the app. The second line's start their own Mac jobs on a pull request that changes them.
    r"\.github/workflows/(app-store|auto-revert|branch-prune|closed-pr-runs|merge-queue|see-it-working|signing-expiry)\.yml",
    r"\.github/workflows/(native-document-polish|site-media|store-scenes|window-chrome)\.yml",
    r"scripts/(check-ci-runners|merge-queue|queue-passes)\.py",  # their self-tests run on Linux too
)]


def needs_mac(paths):
    """No paths at all means the list couldn't be read, so it needs the Macs."""
    return not paths or any(not any(p.fullmatch(path) for p in NO_MAC) for path in paths)


def selftest():
    skips = [["AGENTS.md"], ["README.md", "docs/APP_STORE.md", "docs/images/readme-agent-plan-dark.png"],
             [".agents/skills/the-bar/SKILL.md"], [".github/workflows/branch-prune.yml"],
             ["scripts/check-ci-runners.py", "docs/APP_STORE.md"]]
    runs = [[], ["AGENTS.md", "Sources/OuroMD/web/bridge.js"], ["Sources/OuroMD/web/vditor/README.md"],
            ["Tests/OuroMDTests/Fixtures/plan.md"], ["Resources/Welcome.md"], ["store-assets/app-store/fixtures/a.md"],
            ["Package.resolved"], ["make-app.sh"], ["install.sh"], ["scripts/release-policy.sh"], ["scripts/needs-mac.py"],
            ["scripts/app-store-status.mjs"], ["scripts/app-store-upload-due.py"], ["docs/vditor-vendor-manifest.json"], ["something-new.txt"],
            [".github/workflows/ci.yml"], [".github/workflows/release.yml"], [".github/workflows/app-store-upload.yml"]]
    wrong = [f"{paths} should skip the Macs" for paths in skips if needs_mac(paths)]
    wrong += [f"{paths} should use the Macs" for paths in runs if not needs_mac(paths)]
    for line in wrong:
        print(f"needs-mac selftest: {line}", file=sys.stderr)
    if not wrong:
        print("needs-mac selftest ok")
    return 1 if wrong else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    print("mac=" + ("true" if needs_mac(sys.stdin.read().splitlines()) else "false"))
