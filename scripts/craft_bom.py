#!/usr/bin/env python3
"""Merge what Craft installed into a CycloneDX Bill of Materials, in place.

    scripts/craft_bom.py --db <install.db> [--shipped <file list>] \
        --name <component> --version <version> --upstream-tag <tag> <bom.cdx.json>

<install.db> is Craft's own record of what it installed,
<CraftRoot>/etc/blueprints/install.db (bin/InstallDB.py: packageList holds
packagePath, version and revision, fileList the files each package merged).
Trivy reads no manifest for these libraries, so without this the client's
Bill of Materials holds none of Qt, OpenSSL or the KDE Frameworks.

Build tooling (the categories in TOOLING) and packages that merged no file
(virtual packages) are left out. With --shipped, a list of the paths inside
the shipped package, a package whose shared libraries are all absent from it
is left out too: it was only needed to build.

metadata.component becomes the client, and the Upstream at the Pin is a
component of its own. A Craft package already in the Bill of Materials, by
purl or by name and version, is not added twice.
"""
import argparse
import json
import re
import sqlite3
from pathlib import PurePosixPath
from typing import Any

TOOLING = ("core/", "craft/", "data/", "dev-utils/", "python-modules/", "virtual/")
CLIENT = "owncloud/owncloud-client"
SHARED_LIB = re.compile(r"\.(so(\.\d+)*|dylib|dll)$")
PATCH_LEVEL = re.compile(r"(\d+(?:\.\d+)+)-\d+")
RELEASE = re.compile(r"\d+(?:\.\d+)+")

# NVD vendor:product, only where the Craft package is that product and nothing else.
CPE = {
    "libs/brotli": "google:brotli",
    "libs/cairo": "cairographics:cairo",
    "libs/cyrus-sasl": "cmu:cyrus-sasl",
    "libs/dbus": "freedesktop:dbus",
    "libs/expat": "libexpat_project:libexpat",
    "libs/freetype": "freetype:freetype",
    "libs/gcrypt": "gnupg:libgcrypt",
    "libs/giflib": "giflib_project:giflib",
    "libs/glib": "gnome:glib",
    "libs/gnupg": "gnupg:gnupg",
    "libs/harfbuzz": "harfbuzz_project:harfbuzz",
    "libs/icu": "icu-project:international_components_for_unicode",
    "libs/libcurl": "haxx:curl",
    "libs/libffi": "libffi_project:libffi",
    "libs/libjpeg-turbo": "libjpeg-turbo:libjpeg-turbo",
    "libs/libksba": "gnupg:libksba",
    "libs/liblzma": "tukaani:xz",
    "libs/libpng": "libpng:libpng",
    "libs/libssh2": "libssh2:libssh2",
    "libs/libxml2": "xmlsoft:libxml2",
    "libs/libxslt": "xmlsoft:libxslt",
    "libs/libzstd": "facebook:zstandard",
    "libs/openldap": "openldap:openldap",
    "libs/openssl": "openssl:openssl",
    "libs/pcre2": "pcre:pcre2",
    "libs/pixman": "pixman:pixman",
    "libs/python": "python:python",
    "libs/qt6/qtbase": "qt:qt",
    "libs/sqlite": "sqlite:sqlite",
    "libs/tiff": "libtiff:libtiff",
    "libs/webp": "webmproject:libwebp",
    "libs/zlib": "zlib:zlib",
}


def installed(db: str) -> list[tuple[str, str, str, list[str]]]:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        rows = con.execute(
            "SELECT p.packagePath, p.version, COALESCE(p.revision, ''), f.filename"
            " FROM packageList p LEFT JOIN fileList f ON f.packageId = p.packageId"
            " ORDER BY p.packagePath, p.packageId"
        ).fetchall()
    finally:
        con.close()
    packages: dict[str, tuple[str, str, list[str]]] = {}
    for path, version, revision, filename in rows:
        _, _, files = packages.setdefault(path, (version or "", revision, []))
        if filename:
            files.append(filename.replace("\\", "/"))
    return [(path, v, r, files) for path, (v, r, files) in packages.items()]


def ships(files: list[str], shipped: set[str] | None) -> bool:
    if not files:
        return False
    if shipped is None:
        return True
    libs = {PurePosixPath(f).name for f in files if SHARED_LIB.search(f)}
    return not libs or bool(libs & shipped)


def component(path: str, craft_version: str, revision: str) -> dict[str, Any]:
    name = path.rsplit("/", 1)[-1]
    m = PATCH_LEVEL.fullmatch(craft_version)
    version = m.group(1) if m else craft_version
    c: dict[str, Any] = {
        "bom-ref": f"pkg:generic/{name}@{version}",
        "type": "library",
        "name": name,
        "version": version,
        "purl": f"pkg:generic/{name}@{version}",
    }
    if path in CPE and RELEASE.fullmatch(version):
        c["cpe"] = f"cpe:2.3:a:{CPE[path]}:{version}:*:*:*:*:*:*:*"
    c["properties"] = [{"name": "aity:craft:package", "value": path}, {"name": "aity:craft:version", "value": craft_version}]
    if revision:
        c["properties"].append({"name": "aity:craft:revision", "value": revision})
    return c


def merge(bom: dict[str, Any], packages: list[tuple[str, str, str, list[str]]], shipped: set[str] | None,
          name: str, version: str, upstream_tag: str) -> dict[str, Any]:
    root = bom.setdefault("metadata", {}).setdefault("component", {"type": "application"})
    root.setdefault("bom-ref", f"aity:{name}")
    root.update(name=name, version=version)
    components = bom.setdefault("components", [])
    existing = {c.get("purl"): c for c in components} | {(c.get("name"), c.get("version")): c for c in components}
    seen = set(existing)
    added = [{
        "bom-ref": f"pkg:github/owncloud/client@{upstream_tag}",
        "type": "application",
        "group": "owncloud",
        "name": "client",
        "version": upstream_tag,
        "purl": f"pkg:github/owncloud/client@{upstream_tag}",
    }]
    for path, craft_version, revision, files in packages:
        if path == CLIENT or path.startswith(TOOLING) or not ships(files, shipped):
            continue
        c = component(path, craft_version, revision)
        known = existing.get(c["purl"]) or existing.get((c["name"], c["version"]))
        if known is not None:
            if "cpe" in c:
                known.setdefault("cpe", c["cpe"])
            known.setdefault("properties", []).extend(c["properties"])
            continue
        if c["purl"] in seen or (c["name"], c["version"]) in seen:
            continue
        seen |= {c["purl"], (c["name"], c["version"])}
        added.append(c)
    components.extend(added)
    deps = bom.setdefault("dependencies", [])
    top = next((d for d in deps if d.get("ref") == root["bom-ref"]), None)
    if top is None:
        top = {"ref": root["bom-ref"], "dependsOn": []}
        deps.append(top)
    top.setdefault("dependsOn", []).extend(c["bom-ref"] for c in added)
    deps.extend({"ref": c["bom-ref"], "dependsOn": []} for c in added)
    return bom


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--db", required=True)
    ap.add_argument("--shipped")
    ap.add_argument("--name", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--upstream-tag", required=True)
    ap.add_argument("bom")
    a = ap.parse_args()
    packages = installed(a.db)
    if not packages:
        raise SystemExit(f"{a.db} lists no installed package")
    shipped = None
    if a.shipped:
        with open(a.shipped, encoding="utf-8") as f:
            shipped = {PurePosixPath(line.strip()).name for line in f if line.strip()}
        if not shipped:
            raise SystemExit(f"{a.shipped} lists no file")
    with open(a.bom, encoding="utf-8") as f:
        bom = json.load(f)
    before = len(bom.get("components") or [])
    merge(bom, packages, shipped, a.name, a.version, a.upstream_tag)
    with open(a.bom, "w", encoding="utf-8") as f:
        json.dump(bom, f, indent=2)
        f.write("\n")
    print(f"craft_bom: {len(packages)} Craft packages, components {before} -> {len(bom['components'])}")
    if shipped is not None:
        owned = {PurePosixPath(f).name for _, _, _, files in packages for f in files}
        for lib in sorted(n for n in shipped - owned if SHARED_LIB.search(n)):
            print(f"craft_bom: shipped library owned by no Craft package: {lib}")


if __name__ == "__main__":
    main()
