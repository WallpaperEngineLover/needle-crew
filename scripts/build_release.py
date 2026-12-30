#!/usr/bin/env python3
# Linux/macOS twin of build_release.ps1: release/NeedleCrew-<v>.zip and NeedleParty-<v>-manual.zip
# with the same files and README. Run from anywhere: python3 scripts/build_release.py
import re
import sys
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MOD = ROOT / "mods" / "needle_party"
NEVER = re.compile(r"^(mp_probe|mp_selftest|mp_report|mp_control|mp_logs).*\.gd$|^mp_(\w*test|testlib|haylib|suite|shots|drawprobe|standprobe)\.gd$"
                   r"|^(report\.cfg|ctl\.cfg|rig\.dat)$"
                   r"|\.(dll|so|dylib|exe|np-orig)$")

MANUAL = """NEEDLE CREW {v} - Find The Needle multiplayer mod. Based on NEEDLE PARTY by Luna and Lolfa.

EASY INSTALL (recommended): get the one-click installer here:
https://github.com/Xerionty/needle-crew/releases/latest

MANUAL INSTALL:
1. Close the game. Back up your saves.
2. Copy the "mods" folder into the game folder (next to FindTheNeedle.exe).
3. Open or create override.cfg in the game folder and add:

[autoload]

MPMod="*mods/needle_party/mp.gd"

[steam]

multiplayer_peer/max_channels=16

[debug]

settings/gdscript/always_track_call_stacks=true

4. Start the game from Steam, then NEEDLE CREW in the main menu.

Everyone needs the same version.
Unofficial mod, not affiliated with FindTheNeedleDev.
"""


def mod_files():
    top = sorted(p for p in MOD.iterdir() if p.is_file())
    deeper = sorted(p for p in MOD.rglob("*") if p.is_file() and p.parent != MOD and "native" not in p.relative_to(MOD).parts)
    return [p for p in top + deeper if not NEVER.search(p.name)]


def write_zip(path, entries, stamp):
    path.unlink(missing_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in entries:
            info = zipfile.ZipInfo(name, stamp)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, data)


def main():
    m = re.search(r'const VERSION := "([^"]+)"', (MOD / "mp.gd").read_text(encoding="utf-8"))
    if not m:
        sys.exit("VERSION not found in mp.gd")
    v = m.group(1)
    stamp = time.localtime()[:3] + (12, 0, 0)
    mods = [("mods/needle_party/" + p.relative_to(MOD).as_posix(), p.read_bytes()) for p in mod_files()]
    lic = ("LICENSE.txt", (ROOT / "LICENSE").read_bytes())
    out = ROOT / "release"
    out.mkdir(exist_ok=True)

    full = out / f"NeedleCrew-{v}.zip"
    write_zip(full, [lic, ("README.txt", (ROOT / "docs" / "README.txt").read_bytes()),
                     ("install.bat", (ROOT / "install.bat").read_bytes()),
                     ("uninstall.bat", (ROOT / "uninstall.bat").read_bytes()),
                     ("installer/install.ps1", (ROOT / "installer" / "install.ps1").read_bytes())] + mods, stamp)

    readme = b"\xef\xbb\xbf" + MANUAL.format(v=v).replace("\n", "\r\n").encode("utf-8")
    manual = out / f"NeedleParty-{v}-manual.zip"
    write_zip(manual, [lic] + mods + [("README.txt", readme)], stamp)
    print(f"Built {full} and {manual}")


if __name__ == "__main__":
    main()
