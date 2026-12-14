"""Patches a freshly generated Flutter Android project for InkSync.
  * manifest: network + microphone permissions (flutter create only adds
    INTERNET to the debug manifest, so LAN sync would silently fail in release)
  * gradle: minSdk 24 (the `record` audio plugin needs >= 23)
Usage: patch_android_manifest.py <AndroidManifest.xml> [build.gradle|build.gradle.kts]"""
import re, sys

PERMS = [
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.ACCESS_WIFI_STATE",
    "android.permission.CHANGE_WIFI_MULTICAST_STATE",
    "android.permission.RECORD_AUDIO",
]

def patch(text: str) -> str:
    add = "".join(
        f'    <uses-permission android:name="{p}"/>\n'
        for p in PERMS if p not in text
    )
    if not add:
        return text
    return re.sub(r"(\s*)<application", lambda m: "\n" + add + "    <application", text, count=1)

def patch_gradle(text: str) -> str:
    text = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24", text)
    text = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24", text)
    return text

if __name__ == "__main__":
    for path, fn in zip(sys.argv[1:3], (patch, patch_gradle)):
        src = open(path, encoding="utf-8").read()
        out = fn(src)
        open(path, "w", encoding="utf-8").write(out)
        print(path, "patched" if out != src else "already patched")
