#!/usr/bin/env python3
"""Generate release-manifest.json for the umbrella release.

Reads the assembled artifacts in --assets-dir, computes size and SHA-256 for
every install bundle and per-component update payload, and emits the signed
manifest shape consumed by openbutler-update. Signing happens separately
(openbutler-release-contract sign) so the seed never enters this script.
"""

import argparse
import hashlib
import json
import os
import sys
from datetime import datetime, timezone


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def asset(base_url, assets_dir, filename, fmt, entry):
    path = os.path.join(assets_dir, filename)
    if not os.path.isfile(path):
        sys.exit(f"missing artifact: {path}")
    return {
        "url": f"{base_url}/{filename}",
        "sha256": sha256_of(path),
        "size": os.path.getsize(path),
        "format": fmt,
        "entry": entry,
    }


def strip_v(tag):
    return tag[1:] if tag.startswith("v") else tag


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True, help="product version, YYYY.M.D")
    parser.add_argument("--base-url", required=True, help="umbrella release download base URL")
    parser.add_argument("--assets-dir", required=True, help="directory holding the artifacts")
    parser.add_argument("--daemon", required=True, help="daemon tag (vX.Y.Z)")
    parser.add_argument("--cli", required=True, help="cli tag (vX.Y.Z)")
    parser.add_argument("--executor", required=True, help="executor tag (vX.Y.Z)")
    parser.add_argument("--protocol-min", required=True, help="lowest tested protocol version")
    parser.add_argument("--protocol-max", required=True, help="highest tested protocol version")
    parser.add_argument("--min-updater", required=True, help="minimum updater engine version")
    parser.add_argument("--key-id", required=True, help="signing key identifier")
    parser.add_argument("--released-at", default=None, help="RFC 3339 UTC timestamp (default: now)")
    parser.add_argument("--out", required=True, help="manifest output path")
    args = parser.parse_args()

    version = args.version
    daemon = strip_v(args.daemon)
    cli = strip_v(args.cli)
    executor = strip_v(args.executor)
    base = args.base_url.rstrip("/")

    targets = {}
    for target_id in ("linux-amd64", "linux-arm64", "windows-amd64"):
        is_windows = target_id.startswith("windows-")
        exe = ".exe" if is_windows else ""
        install_ext = "zip" if is_windows else "tar.gz"
        install_name = f"openbutler-{version}-{target_id}.{install_ext}"
        targets[target_id] = {
            "install": asset(
                base,
                args.assets_dir,
                install_name,
                "zip" if is_windows else "tar.gz",
                f"openbutler-{version}-{target_id}/",
            ),
            "update": {
                "daemon": asset(
                    base,
                    args.assets_dir,
                    f"openbutlerd-{daemon}-{target_id}-update.tar.gz",
                    "tar.gz",
                    f"openbutlerd{exe}",
                ),
                "cli": asset(
                    base,
                    args.assets_dir,
                    f"openbutler-{cli}-{target_id}-update.tar.gz",
                    "tar.gz",
                    f"openbutler{exe}",
                ),
                "executor": asset(
                    base,
                    args.assets_dir,
                    f"openbutler-executor-{executor}-{target_id}-update.tar.gz",
                    "tar.gz",
                    f"openbutler-executor{exe}",
                ),
            },
        }

    manifest = {
        "schema": 1,
        "product": "openbutler",
        "version": version,
        "channel": "stable",
        "released_at": args.released_at
        or datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "key_id": args.key_id,
        "min_updater": args.min_updater,
        "protocol": {"min": strip_v(args.protocol_min), "max": strip_v(args.protocol_max)},
        "components": {"daemon": daemon, "cli": cli, "executor": executor},
        "targets": targets,
    }
    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
