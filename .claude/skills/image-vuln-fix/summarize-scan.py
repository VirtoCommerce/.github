#!/usr/bin/env python3
"""Compact digest of Trivy JSON results, so the analysis reads a table instead of megabytes.

Usage: python -I summarize-scan.py <dir-or-file> [...] [--pkg name ...]

Reads every *.json under the given paths (one Trivy `image` result per file, as the scan
artifacts of scheduled-image-vulnerability-scan.yml or a build's trivy-scan job are) and prints,
per image:
  - the image reference, OS, creation date, source repository and revision labels;
  - whether the image's own layers upgrade OS packages at build time (apk upgrade / apt-get
    upgrade): yes means a rebuild alone picks up an OS fix, no means the Dockerfile needs it;
  - every vulnerability: id, severity, class (os = OS package, lang = application dependency),
    package, installed -> fixed version, and the first affected path for lang packages;
  - with --pkg, the installed version of those packages even when they are not vulnerable.
Duplicates (one package at the same version in many paths) are folded into one line with a count.
"""
import json
import pathlib
import re
import sys

UPGRADE = re.compile(r"apk (-\S+ )*upgrade|apt-get (-\S+ )*(dist-)?upgrade|apt (-\S+ )*upgrade|dnf (-\S+ )*upgrade|microdnf (-\S+ )*upgrade")


def files(args):
    for a in args:
        p = pathlib.Path(a)
        if p.is_dir():
            # Artifact folders are named like the file inside (<image>.json/<image>.json).
            yield from sorted(f for f in p.rglob("*.json") if f.is_file())
        elif p.is_file() and p.suffix == ".json":
            yield p


def summarize(path, pkgs):
    try:
        d = json.loads(path.read_text(encoding="utf-8"))
    except (ValueError, UnicodeDecodeError) as e:
        print(f"## {path.name}: not a Trivy result ({e})")
        return
    if "Results" not in d and "ArtifactName" not in d:
        return
    meta = d.get("Metadata") or {}
    cfg = meta.get("ImageConfig") or {}
    labels = (cfg.get("config") or {}).get("Labels") or {}
    os_ = meta.get("OS") or {}
    history = [h.get("created_by") or "" for h in cfg.get("history") or []]
    # Only the image's own layers count: the base image's history comes first, but an upgrade
    # in the base does not help once the base is old. The last FROM boundary is not recorded,
    # so report the last upgrade step's position too.
    up = [i for i, h in enumerate(history) if UPGRADE.search(h)]
    print(f"## {d.get('ArtifactName', path.name)}")
    print(f"os: {os_.get('Family', '?')} {os_.get('Name', '')} | created: {(cfg.get('created') or '')[:16]}"
          f" | upgrade-at-build: {'yes (layer %d of %d)' % (up[-1] + 1, len(history)) if up else 'no'}")
    src = labels.get("org.opencontainers.image.source")
    rev = labels.get("org.opencontainers.image.revision")
    if src or rev:
        print(f"source: {src or '?'} @ {(rev or '?')[:12]}")

    vulns = {}
    found = {}
    for r in d.get("Results") or []:
        cls = "os" if r.get("Class") == "os-pkgs" else "lang"
        for p in r.get("Packages") or []:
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
    for (vid, cls, inst, fix, _), e in sorted(vulns.items(), key=lambda kv: (kv[1]["sev"], kv[0])):
        where = f" | {e['where'][:90]}" if cls == "lang" else ""
        count = f" x{e['n']}" if cls == "lang" and e["n"] > 1 else ""
        print(f"- {vid} {e['sev']} {cls} {','.join(e['pkgs'])} {inst} -> {fix}{count}{where}")
    for name in pkgs:
        if name in found:
            print(f"pkg {name}: {', '.join(sorted(found[name]))}")
    print()


def main(argv):
    pkgs, paths, i = set(), [], 0
    while i < len(argv):
        if argv[i] == "--pkg" and i + 1 < len(argv):
            pkgs.add(argv[i + 1])
            i += 2
        else:
            paths.append(argv[i])
            i += 1
    if not paths:
        print(__doc__)
        return 2
    for f in files(paths):
        summarize(f, pkgs)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
