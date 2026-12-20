#!/usr/bin/env python3
"""Software-factory lane classifier for Dependabot PRs (stdlib only).

Reads one JSON object describing a PR and prints a lane decision:

    {"author": ..., "ecosystem": ..., "update_type": ...,
     "dependencies": [...], "files": [{"filename": ..., "status": ...}],
     "mode": "dry-run" | "assisted" | "auto"}

Lanes mirror .github/automation-policy.yml:
  green   automatable once armed (actions pin bumps, confined pip)
  yellow  maintainer approval required, then automatable
  red     manual deliberate PR only
  ignored not a trusted author; the factory does not touch the PR

Safety defaults: anything unrecognised is yellow, manual dependencies and
red paths are red, and majors are never green. This script never merges;
the workflow decides what to do with the lane, and only in assisted/auto
modes (see automation-policy.yml).
"""

import argparse
import fnmatch
import json
import sys

TRUSTED_AUTHOR = "dependabot[bot]"
MANUAL_DEPENDENCIES = {"sherpa-onnx", "llm.swift"}

RED_PATHS = [
    "Sources/**",
    "Tests/**",
    "scripts/**",
    "*.entitlements",
    ".github/automation-policy.yml",
    ".github/scripts/**",
    ".github/workflows/factory.yml",
    ".github/CODEOWNERS",
]

GREEN_FILES = {
    "github-actions": [".github/workflows/*.yml", ".github/workflows/*.yaml"],
    "pip": [".github/requirements/*"],
}


def _matches(path, patterns):
    return any(fnmatch.fnmatchcase(path, p) for p in patterns)


def classify(pr):
    reasons = []
    author = pr.get("author", "")
    if author != TRUSTED_AUTHOR:
        return "ignored", [f"author {author!r} is not the trusted Dependabot bot"]

    files = pr.get("files") or []
    paths = [f.get("filename", "") for f in files]
    deps = [d.strip().lower() for d in pr.get("dependencies") or [] if d.strip()]
    manual = [d for d in deps if d in MANUAL_DEPENDENCIES]
    ecosystem = (pr.get("ecosystem") or "").strip()
    update_type = pr.get("update_type") or ""

    red_hits = [p for p in paths if _matches(p, RED_PATHS)]
    if red_hits:
        reasons.append(f"touches red-lane path(s): {', '.join(sorted(red_hits))}")
    if manual:
        reasons.append(
            f"bumps deliberately pinned dependenc(ies): {', '.join(sorted(manual))} "
            "(AGENTS.md: exact pins, manual bumps only)"
        )
    if reasons:
        return "red", reasons

    if ecosystem == "swift":
        return "yellow", [
            "Swift package bump: production speech/LLM dependency, needs a "
            "maintainer to check the upstream API/behaviour notes"
        ]

    if ecosystem not in GREEN_FILES:
        return "yellow", [f"ecosystem {ecosystem!r} is not green-listed; defaulting to yellow"]

    if update_type.endswith("semver-major"):
        return "yellow", ["major version bump is never auto-merged"]

    if not files:
        return "yellow", ["no changed files reported; refusing to guess"]

    unmodified = [f"{f.get('filename')} ({f.get('status')})" for f in files
                  if f.get("status") != "modified"]
    if unmodified:
        return "yellow", [
            "non-modified file(s) (added/removed/renamed): "
            + ", ".join(sorted(unmodified))
        ]

    allowed = GREEN_FILES[ecosystem]
    outside = [p for p in paths if not _matches(p, allowed)]
    if outside:
        return "yellow", [
            f"file(s) outside the {ecosystem} green allowlist: {', '.join(sorted(outside))}"
        ]

    return "green", [
        f"{ecosystem} bump by the trusted bot, confined to allowlisted "
        f"file(s) ({', '.join(sorted(paths))}), update type {update_type or 'unknown'}"
    ]


def markdown(pr, lane, reasons):
    mode = pr.get("mode") or "dry-run"
    title = {
        "green": "🟢 Software factory: **green lane**",
        "yellow": "🟡 Software factory: **yellow lane** (maintainer approval required)",
        "red": "🔴 Software factory: **red lane** (manual PR only, never automatic)",
        "ignored": "Software factory: ignored",
    }[lane]
    action = (
        "Dry-run mode: this decision is recorded for review only; "
        "nothing was merged or queued by the factory."
        if mode == "dry-run"
        else "See .github/automation-policy.yml for what happens next in this lane."
    )
    body = "\n".join(
        [
            "<!-- software-factory -->",
            f"## {title}",
            "",
            *[f"- {r}" for r in reasons],
            "",
            f"Mode: `{mode}` · Policy: `.github/automation-policy.yml` · "
            "Classifier: `.github/scripts/factory-classify.py`",
            "",
            action,
            "",
        ]
    )
    return body


def self_test():
    base_files = [{"filename": ".github/requirements/requirements.txt", "status": "modified"}]
    cases = [
        # (name, pr, expected lane)
        ("pip green",
         {"author": TRUSTED_AUTHOR, "ecosystem": "pip",
          "update_type": "version-update:semver-minor",
          "dependencies": ["huggingface-hub"], "files": base_files}, "green"),
        ("actions green",
         {"author": TRUSTED_AUTHOR, "ecosystem": "github-actions",
          "update_type": "version-update:semver-minor",
          "dependencies": ["actions/checkout"],
          "files": [{"filename": ".github/workflows/ci.yml", "status": "modified"}]}, "green"),
        ("swift fluidaudio yellow",
         {"author": TRUSTED_AUTHOR, "ecosystem": "swift",
          "update_type": "version-update:semver-patch",
          "dependencies": ["fluidaudio"],
          "files": [{"filename": "Package.resolved", "status": "modified"}]}, "yellow"),
        ("swift sherpa red",
         {"author": TRUSTED_AUTHOR, "ecosystem": "swift",
          "update_type": "version-update:semver-major",
          "dependencies": ["sherpa-onnx"],
          "files": [{"filename": "Package.resolved", "status": "modified"}]}, "red"),
        ("factory itself red",
         {"author": TRUSTED_AUTHOR, "ecosystem": "github-actions",
          "update_type": "version-update:semver-minor",
          "dependencies": ["actions/checkout"],
          "files": [{"filename": ".github/workflows/factory.yml", "status": "modified"}]}, "red"),
        ("actions major yellow",
         {"author": TRUSTED_AUTHOR, "ecosystem": "github-actions",
          "update_type": "version-update:semver-major",
          "dependencies": ["actions/checkout"],
          "files": [{"filename": ".github/workflows/ci.yml", "status": "modified"}]}, "yellow"),
        ("actions added file yellow",
         {"author": TRUSTED_AUTHOR, "ecosystem": "github-actions",
          "update_type": "version-update:semver-patch",
          "dependencies": ["actions/checkout"],
          "files": [{"filename": ".github/workflows/new.yml", "status": "added"}]}, "yellow"),
        ("unknown ecosystem yellow",
         {"author": TRUSTED_AUTHOR, "ecosystem": "npm",
          "update_type": "version-update:semver-patch",
          "dependencies": ["left-pad"], "files": base_files}, "yellow"),
        ("human ignored",
         {"author": "Mr-Sunglasses", "ecosystem": "github-actions",
          "update_type": "version-update:semver-patch",
          "dependencies": ["actions/checkout"],
          "files": [{"filename": ".github/workflows/ci.yml", "status": "modified"}]}, "ignored"),
    ]
    failures = []
    for name, pr, expected in cases:
        lane, _ = classify(pr)
        status = "ok" if lane == expected else "FAIL"
        print(f"{status}: {name} -> {lane} (expected {expected})")
        if lane != expected:
            failures.append(name)
    if failures:
        print(f"self-test FAILED: {', '.join(failures)}", file=sys.stderr)
        return 1
    print("self-test passed")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", help="JSON file describing the PR")
    parser.add_argument("--markdown-out", help="also write the PR comment body here")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        return self_test()

    with open(args.input, encoding="utf-8") as fh:
        pr = json.load(fh)
    lane, reasons = classify(pr)
    print(json.dumps({"lane": lane, "reasons": reasons}))
    if args.markdown_out:
        with open(args.markdown_out, "w", encoding="utf-8") as fh:
            fh.write(markdown(pr, lane, reasons))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
