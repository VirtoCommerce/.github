#!/usr/bin/env python3
"""Compact digest of Trivy JSON results, so the analysis reads a table instead of megabytes.

Usage: python -I summarize-scan.py <dir-or-file> [...] [--pkg name [name ...]]

Reads every *.json under the given paths (one Trivy `image` result per file, as the scan
artifacts of scheduled-image-vulnerability-scan.yml or a build's trivy-scan job are) and prints,
per image:
  - the image reference, OS, creation date, source repository and revision labels;
  - whether OS packages are upgraded at build time (apk upgrade / apt-get upgrade) and in which
    layer: `yes` = the last upgrade layer was made by this build (within a day of the image's
    creation), so a rebuild picks up an OS fix; `old` = the last upgrade layer is older (it is
    in the base image, or came from a layer cache), so a rebuild may reuse it: check the final
    stage of the Dockerfile and the build's cache settings; `no` = no upgrade anywhere;
  - every vulnerability: id, severity, class (os = OS package, lang = application dependency),
    package, installed -> fixed version, and the first affected path for lang packages;
  - with --pkg, the installed version of those packages even when they are not vulnerable.
Duplicates (one package at the same version in many paths) are folded into one line with a count.
Exits 1 when no Trivy result was found (a wrong path must not read as "no vulnerabilities").
"""
import argparse
import datetime
import json
import pathlib
import re
import sys

UPGRADE = re.compile(r"\b(apk|apt-get|apt|dnf|microdnf) (-\S+ )*(dist-)?upgrade")
# Same ranks as scripts/Publish-ImageScanReport.ps1 ($sevOrder).
SEVERITY = {"CRITICAL": 0, "HIGH": 1, "MEDIUM": 2, "LOW": 3, "UNKNOWN": 4}
SAME_BUILD = datetime.timedelta(days=1)


def files(args):
    for a in args:
        p = pathlib.Path(a)
        if p.is_dir():
            # Artifact folders are named like the file inside (<image>.json/<image>.json).
            yield from sorted(f for f in p.rglob("*.json") if f.is_file())
        elif p.is_file() and p.suffix == ".json":
            yield p
        else:
            print(f"error: {a}: no such directory or .json file", file=sys.stderr)


def when(s):
    """Parse an RFC 3339 timestamp (nanoseconds and a Z allowed); None if it can't be read."""
    m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)", s or "")
    return datetime.datetime.fromisoformat(m.group(1)) if m else None


def upgrade_state(cfg):
    # Docker history does not mark where the base image ends, and an upgrade layer of the base
    # (or one reused from a layer cache) does not refresh anything on a rebuild. So a layer
    # counts as "this build" only when it was created close to the image itself.
    history = cfg.get("history") or []
    up = [i for i, h in enumerate(history) if UPGRADE.search(h.get("created_by") or "")]
    if not up:
        return "no"
    last = history[up[-1]]
    pos = f"layer {up[-1] + 1} of {len(history)}"
    image, layer = when(cfg.get("created")), when(last.get("created"))
    if image and layer and image - layer > SAME_BUILD:
        return f"old ({pos}, made {layer:%Y-%m-%d}: base image or cached layer)"
    return f"yes ({pos})"


def summarize(path, pkgs):
    try:
        d = json.loads(path.read_text(encoding="utf-8"))
    except (ValueError, UnicodeDecodeError) as e:
        print(f"## {path.name}: not a Trivy result ({e})")
        return False
    if not isinstance(d, dict) or ("Results" not in d and "ArtifactName" not in d):
        return False
    meta = d.get("Metadata") or {}
    cfg = meta.get("ImageConfig") or {}
    labels = (cfg.get("config") or {}).get("Labels") or {}
    os_ = meta.get("OS") or {}
    print(f"## {d.get('ArtifactName', path.name)}")
    print(f"os: {os_.get('Family', '?')} {os_.get('Name', '')} | created: {(cfg.get('created') or '')[:16]}"
          f" | upgrade-at-build: {upgrade_state(cfg)}")
    src = labels.get("org.opencontainers.image.source")
    rev = labels.get("org.opencontainers.image.revision")
    if src or rev:
        print(f"source: {src or '?'} @ {(rev or '?')[:12]}")

    vulns = {}
    found = {}
    for r in d.get("Results") or []:
        cls = "os" if r.get("Class") == "os-pkgs" else "lang"
        for p in (r.get("Packages") or []) if pkgs else []:
            if p.get("Name") in pkgs:
                found.setdefault(p["Name"], set()).add(p.get("Version", "?") + ("-" + p["Release"] if p.get("Release") else ""))
        for v in r.get("Vulnerabilities") or []:
            # OS packages of one source (busybox, busybox-binsh, ssl_client) share a line; a lang
            # package keeps its own, with the number of paths it was found in.
            pkg = v.get("PkgName")
            key = (v["VulnerabilityID"], cls, v.get("InstalledVersion"), v.get("FixedVersion") or "-", "" if cls == "os" else pkg)
            e = vulns.setdefault(key, {"sev": v.get("Severity", "?"), "pkgs": [], "n": 0, "where": v.get("PkgPath") or r.get("Target", "")})
            if pkg not in e["pkgs"]:
                e["pkgs"].append(pkg)
            e["n"] += 1
    if not vulns:
        print("vulnerabilities: none")
    for (vid, cls, inst, fix, _), e in sorted(vulns.items(), key=lambda kv: (SEVERITY.get(kv[1]["sev"], 9), kv[0])):
        where = f" | {e['where'][:90]}" if cls == "lang" else ""
        count = f" x{e['n']}" if cls == "lang" and e["n"] > 1 else ""
        print(f"- {vid} {e['sev']} {cls} {','.join(e['pkgs'])} {inst} -> {fix}{count}{where}")
    for name in pkgs:
        if name in found:
            print(f"pkg {name}: {', '.join(sorted(found[name]))}")
    print()
    return True


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="+", help="Trivy JSON files or folders holding them")
    ap.add_argument("--pkg", nargs="+", action="extend", default=[], help="also print these packages' installed versions")
    args = ap.parse_args(argv)
    pkgs = set(args.pkg)
    done = sum(summarize(f, pkgs) for f in files(args.paths))
    if not done:
        print("error: no Trivy result found under the given paths", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
