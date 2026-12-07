"""Use media-kit's "full" libmpv on Android instead of the default one.

The default Android build of libmpv leaves out some decoders, among them
Dolby TrueHD (silent audio on many remuxes) and Blu-ray (PGS) subtitles.
media-kit also publishes a "full" build with every FFmpeg decoder. This
script points the media_kit_libs_android_video plugin at those jars.

Run after `flutter pub get`, from the app folder. Needs GH_TOKEN for the
GitHub API. Prints FULL_MPV=1 (to $GITHUB_ENV when set) if it worked; on any
problem it leaves the plugin alone and the default build is used.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

REPO = "media-kit/libmpv-android-video-build"
URL = re.compile(r"https://github\.com/media-kit/libmpv-android-video-build/releases/download/(v[\d.]+)/default-([\w-]+)\.jar")


def plugin_gradle() -> Path:
    config = json.loads(Path(".dart_tool/package_config.json").read_text())
    for p in config["packages"]:
        if p["name"] == "media_kit_libs_android_video":
            root = Path(p["rootUri"].removeprefix("file://"))
            for name in ("build.gradle.kts", "build.gradle"):
                if (root / "android" / name).exists():
                    return root / "android" / name
    raise SystemExit("media_kit_libs_android_video not found")


def download(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "stream-player-ci"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def release_assets(tag: str | None) -> tuple[str, set[str]]:
    """(tag, asset names) for this tag, or the newest release with full jars."""
    out = subprocess.run(["gh", "api", f"repos/{REPO}/releases?per_page=30"],
                         capture_output=True, text=True, check=True).stdout
    releases = json.loads(out)
    by_tag = {r["tag_name"]: {a["name"] for a in r["assets"]} for r in releases if not r.get("draft")}
    if tag in by_tag and "full-arm64-v8a.jar" in by_tag[tag]:
        return tag, by_tag[tag]
    # Newer builds than the plugin's own garbled HEVC with hardware decoding
    # on Fire TV, so take the newest full build no newer than the plugin's
    # (or MPV_TAG if set).
    want = os.environ.get("MPV_TAG")
    if want:
        if "full-arm64-v8a.jar" in by_tag.get(want, set()):
            return want, by_tag[want]
        raise SystemExit(f"{want} has no full jars")

    def ver(t: str) -> tuple[int, ...]:
        return tuple(int(x) for x in re.findall(r"\d+", t))

    for r in sorted(releases, key=lambda r: ver(r["tag_name"]), reverse=True):
        if tag and ver(r["tag_name"]) > ver(tag):
            continue
        names = by_tag.get(r["tag_name"], set())
        if "full-arm64-v8a.jar" in names and "full-armeabi-v7a.jar" in names:
            return r["tag_name"], names
    for r in releases:
        names = by_tag.get(r["tag_name"], set())
        if "full-arm64-v8a.jar" in names and "full-armeabi-v7a.jar" in names:
            return r["tag_name"], names
    raise SystemExit("No release has full jars")


def main() -> None:
    gradle = plugin_gradle()
    text = gradle.read_text()
    found = URL.findall(text)
    if not found:
        raise SystemExit(f"No default jars in {gradle}")
    old_tag = found[0][0]
    tag, assets = release_assets(old_tag)
    for _, abi in sorted(set(found)):
        if f"full-{abi}.jar" not in assets:
            raise SystemExit(f"{tag} has no full-{abi}.jar")
    new = text
    for _, abi in sorted(set(found)):
        old_md5 = hashlib.md5(download(f"https://github.com/{REPO}/releases/download/{old_tag}/default-{abi}.jar")).hexdigest()
        full = download(f"https://github.com/{REPO}/releases/download/{tag}/full-{abi}.jar")
        new_md5 = hashlib.md5(full).hexdigest()
        if old_md5 not in new:
            raise SystemExit(f"Couldn't find the checksum for default-{abi}.jar")
        new = new.replace(old_md5, new_md5).replace(f"default-{abi}.jar", f"full-{abi}.jar")
        print(f"{abi}: full jar {len(full) / 1e6:.1f} MB")
    new = new.replace(f"/download/{old_tag}/", f"/download/{tag}/").replace(f"{old_tag}/full-", f"{tag}/full-")
    gradle.write_text(new)
    print(f"Using the full libmpv ({tag}) in {gradle}")
    env = os.environ.get("GITHUB_ENV")
    if env:
        with open(env, "a") as f:
            f.write("FULL_MPV=1\n")


if __name__ == "__main__":
    try:
        main()
    except SystemExit as e:
        print(f"::warning::Keeping the default Android libmpv: {e}")
    except Exception as e:  # noqa: BLE001
        print(f"::warning::Keeping the default Android libmpv: {e!r}")
    sys.exit(0)
