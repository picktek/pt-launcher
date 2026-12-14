#!/usr/bin/env python3
"""Check the signed shipping bundle for the removed Dock/AX feature."""

import argparse
import plistlib
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    app = parser.parse_args().app.resolve()
    info_path = app / "Contents/Info.plist"
    if not info_path.is_file():
        parser.error(f"Not an application bundle: {app}")

    # Check the artifact, including stale resources from incremental builds.
    subprocess.run(["codesign", "--verify", "--deep", "--strict", "--all-architectures", str(app)], check=True)
    signed = subprocess.run(["codesign", "-d", "--entitlements", ":-", str(app)], check=True, capture_output=True)
    entitlements = plistlib.loads(signed.stdout)
    failures = []
    if entitlements.get("com.apple.security.app-sandbox") is not True:
        failures.append("App Sandbox entitlement is missing")

    forbidden = (b"AXIsProcessTrusted", b"AXUIElement", b"Privacy_Accessibility", b"DockReadBridge", b"PTDockController", b"Allow Dock access", b"Try Dock names")
    macho_magic = {bytes.fromhex(value) for value in ("feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}
    binaries = scripts = 0
    for path in app.rglob("*"):
        relative = path.relative_to(app)
        if any(name in path.name for name in ("DockReadBridge", "DockSample", "PT Dock Sample", "DockLabelReader")):
            failures.append(f"Removed Dock artifact remains: {relative}")
        if not path.is_file() or path.is_symlink():
            continue
        if path.name == "Info.plist":
            info = plistlib.loads(path.read_bytes())
            if "NSAccessibilityUsageDescription" in info:
                failures.append(f"Accessibility permission purpose remains: {relative}")
        with path.open("rb") as stream:
            magic = stream.read(4)
        if magic in macho_magic:
            binaries += 1
            kind = subprocess.check_output(["file", "-b", str(path)], text=True)
            if "executable" in kind:
                signature = subprocess.run(["codesign", "-d", "--entitlements", ":-", str(path)], check=True, capture_output=True)
                rights = plistlib.loads(signature.stdout) if signature.stdout.strip() else {}
                if rights.get("com.apple.security.app-sandbox") is not True:
                    failures.append(f"Executable is not sandboxed: {relative}")
                if path.name == "ClaudeDesktopUsageReader" and rights != {"com.apple.security.app-sandbox": True, "com.apple.security.inherit": True}:
                    failures.append(f"Usage reader must have only sandbox and inheritance entitlements: {relative}")
            content = path.read_bytes()
        elif path.suffix == ".scpt":
            scripts += 1
            content = subprocess.check_output(["osadecompile", str(path)])
        elif path.suffix in (".js", ".applescript"):
            content = path.read_bytes()
        else:
            continue
        for token in forbidden:
            if token in content:
                failures.append(f"Removed Dock/AX code {token.decode()} in {relative}")

    if not binaries or not scripts:
        failures.append("Expected app binaries and profile launch scripts are missing")
    if failures:
        raise SystemExit("FAIL:\n" + "\n".join(f"- {failure}" for failure in failures))
    print(f"PASS: signed sandboxed bundle; {binaries} Mach-O files and {scripts} scripts contain no Dock reader, AX access, permission prompt, or sample app")


if __name__ == "__main__":
    main()
