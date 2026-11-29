#!/usr/bin/env python3
"""Build the LMS plugin zip and update repo.xml.

    python scripts/build_release.py

Reads the version from Lively/install.xml, writes dist/Lively-<version>.zip
(install.xml at the zip root, as LMS's PluginDownloader expects) and rewrites
repo.xml with that version, the release download URL and the zip's SHA-1.

Then publish the zip as a GitHub release asset under tag v<version> and push
repo.xml to main. LMS users add this URL under Settings > Plugins >
Additional repositories:
    https://raw.githubusercontent.com/Gawkat/lively/main/repo.xml
"""

import hashlib
import re
import sys
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
PLUGIN_DIR = ROOT / "Lively"
DIST = ROOT / "dist"
REPO_XML = ROOT / "repo.xml"
GITHUB = "https://github.com/Gawkat/lively"

EXCLUDE = re.compile(r"(^|/)(\.|__pycache__/)|~$|\.bak$")


def read_install_xml():
    text = (PLUGIN_DIR / "install.xml").read_text(encoding="utf-8")
    version = re.search(r"<version>([^<]+)</version>", text).group(1).strip()
    min_target = re.search(r"<minVersion>([^<]+)</minVersion>", text).group(1).strip()
    return version, min_target


def english_string(token):
    strings = (PLUGIN_DIR / "strings.txt").read_text(encoding="utf-8")
    m = re.search(rf"^{token}\s*\n\s+EN\t(.+)$", strings, re.M)
    return m.group(1).strip() if m else token


def build_zip(version):
    DIST.mkdir(exist_ok=True)
    zip_path = DIST / f"Lively-{version}.zip"
    files = sorted(
        p for p in PLUGIN_DIR.rglob("*")
        if p.is_file() and not EXCLUDE.search(p.relative_to(PLUGIN_DIR).as_posix())
    )
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in files:
            arcname = path.relative_to(PLUGIN_DIR).as_posix()
            # fixed timestamp so rebuilding unchanged sources gives the same SHA-1
            info = zipfile.ZipInfo(arcname, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            zf.writestr(info, path.read_bytes())
        # the licence lives at the repo root, but belongs in every copy of the plugin
        info = zipfile.ZipInfo("LICENSE", date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        zf.writestr(info, (ROOT / "LICENSE").read_bytes())
    return zip_path, len(files) + 1


def write_repo_xml(version, min_target, sha):
    url = f"{GITHUB}/releases/download/v{version}/Lively-{version}.zip"
    REPO_XML.write_text(
        f"""<?xml version="1.0"?>
<extensions>
	<details>
		<title lang="EN">Lively</title>
	</details>
	<plugins>
		<plugin name="Lively" version="{version}" minTarget="{min_target}" maxTarget="*">
			<title lang="EN">{escape(english_string("PLUGIN_LIVELY"))}</title>
			<desc lang="EN">{escape(english_string("PLUGIN_LIVELY_DESC"))}</desc>
			<creator>Gawkat</creator>
			<category>musicservices</category>
			<link>{GITHUB}</link>
			<icon>https://raw.githubusercontent.com/Gawkat/lively/main/Lively/HTML/EN/plugins/Lively/html/images/icon.png</icon>
			<url>{url}</url>
			<sha>{sha}</sha>
		</plugin>
	</plugins>
</extensions>
""",
        encoding="utf-8",
        newline="\n",
    )
    return url


def main():
    version, min_target = read_install_xml()
    zip_path, count = build_zip(version)
    sha = hashlib.sha1(zip_path.read_bytes()).hexdigest()
    url = write_repo_xml(version, min_target, sha)

    print(f"Built {zip_path.relative_to(ROOT)} ({count} files)")
    print(f"SHA-1 {sha}")
    print(f"repo.xml points to {url}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
