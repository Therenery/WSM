#!/usr/bin/env python3
"""Patch a WSM OpenCore image for Tahoe on Windows (runs inside WSL, as root).

Usage:
  patch-opencore.py <mounted-ESP-dir> --serial S --mlb M --uuid U --rom 001122334455
                    [--product iMac20,1] [--webgl <dir containing Lilu.kext and ReimsMetalCompat.kext>]

What it does:
  1. Adds the two "Reims Tahoe" kernel patches (kern.hv_vmm_present, kern.hibernatecount)
     that make Apple ID sign-in work. MaxKernel is opened to 25.99.99.
  2. Sets the SMBIOS identity (default iMac20,1; MacPro7,1 boot-loops on WSM's OpenCore).
  3. Optional: copies Lilu.kext + ReimsMetalCompat.kext and adds -reimsmetal (WebGL).
"""
import argparse
import os
import plistlib
import shutil
import sys

BOOT_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("esp")
    ap.add_argument("--serial", required=True)
    ap.add_argument("--mlb", required=True)
    ap.add_argument("--uuid", required=True)
    ap.add_argument("--rom", required=True, help="12 hex digits")
    ap.add_argument("--product", default="iMac20,1")
    ap.add_argument("--patches", default=os.path.join(os.path.dirname(__file__), "kernel-patches.plist"))
    ap.add_argument("--webgl", default=None)
    a = ap.parse_args()

    cfg_path = os.path.join(a.esp, "EFI", "OC", "config.plist")
    with open(cfg_path, "rb") as f:
        cfg = plistlib.load(f)

    # 1. kernel patches (replace any earlier copy of ours)
    with open(a.patches, "rb") as f:
        ours = plistlib.load(f)["Patch"]
    patches = [p for p in cfg["Kernel"].get("Patch", []) if "Reims" not in p.get("Comment", "")]
    patches.extend(ours)
    cfg["Kernel"]["Patch"] = patches

    # 2. SMBIOS identity
    g = cfg["PlatformInfo"]["Generic"]
    g["SystemProductName"] = a.product
    g["SystemSerialNumber"] = a.serial
    g["MLB"] = a.mlb
    g["SystemUUID"] = a.uuid.upper()
    g["ROM"] = bytes.fromhex(a.rom)

    # 3. WebGL bridge
    if a.webgl:
        kexts_dir = os.path.join(a.esp, "EFI", "OC", "Kexts")
        os.makedirs(kexts_dir, exist_ok=True)
        for name in ("Lilu.kext", "ReimsMetalCompat.kext"):
            dst = os.path.join(kexts_dir, name)
            shutil.rmtree(dst, ignore_errors=True)
            shutil.copytree(os.path.join(a.webgl, name), dst)
        base = {"Arch": "x86_64", "Enabled": True, "PlistPath": "Contents/Info.plist", "MaxKernel": ""}
        cfg["Kernel"]["Add"] = [
            dict(base, BundlePath="Lilu.kext", Comment="Lilu", ExecutablePath="Contents/MacOS/Lilu", MinKernel="25.3.0"),
            dict(base, BundlePath="ReimsMetalCompat.kext", Comment="ReimsMetalCompat",
                 ExecutablePath="Contents/MacOS/ReimsMetalCompat", MinKernel="25.3.0", MaxKernel="25.99.99"),
        ]
        nv = cfg["NVRAM"]["Add"][BOOT_GUID]
        args = nv.get("boot-args", "").split()
        if "-reimsmetal" not in args:
            args.append("-reimsmetal")
        nv["boot-args"] = " ".join(args)

    with open(cfg_path, "wb") as f:
        plistlib.dump(cfg, f)
    print("patched:", cfg_path, "| webgl:", bool(a.webgl))
    return 0


if __name__ == "__main__":
    sys.exit(main())
