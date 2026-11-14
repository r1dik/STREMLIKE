"""Adjusts the Android project that `flutter create` generates in CI:
release signing with the key from GitHub secrets (when it's set).

Run from the app folder after copying android_overlay over android/.
"""

import os
import re
import sys
from pathlib import Path

app = Path("android/app")
kts = app / "build.gradle.kts"
groovy = app / "build.gradle"
signed = bool(os.environ.get("KEYSTORE_PATH"))

if kts.exists():
    f = kts
    s = f.read_text()
    if signed:
        block = '''
    signingConfigs {
        create("release") {
            storeFile = file(System.getenv("KEYSTORE_PATH"))
            storePassword = System.getenv("KEYSTORE_PASSWORD")
            keyAlias = "streamplayer"
            keyPassword = System.getenv("KEYSTORE_PASSWORD")
        }
    }

    buildTypes {'''
        s = s.replace("\n    buildTypes {", block, 1)
        s = s.replace('signingConfig = signingConfigs.getByName("debug")',
                      'signingConfig = signingConfigs.getByName("release")')
elif groovy.exists():
    f = groovy
    s = f.read_text()
    if signed:
        block = '''
    signingConfigs {
        release {
            storeFile file(System.getenv("KEYSTORE_PATH"))
            storePassword System.getenv("KEYSTORE_PASSWORD")
            keyAlias "streamplayer"
            keyPassword System.getenv("KEYSTORE_PASSWORD")
        }
    }

    buildTypes {'''
        s = s.replace("\n    buildTypes {", block, 1)
        s = s.replace("signingConfig = signingConfigs.debug", "signingConfig = signingConfigs.release")
        s = s.replace("signingConfig signingConfigs.debug", "signingConfig signingConfigs.release")
else:
    sys.exit("No android/app/build.gradle(.kts) found")

# media_kit needs Android 5+; notifications/installer code checks versions itself.
s = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = maxOf(flutter.minSdkVersion, 21)", s) \
    if f is kts else re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion Math.max(flutter.minSdkVersion, 21)", s)

f.write_text(s)

# Android's release "lint" check only looks for warnings, and it crashes on
# some plugins with newer toolchains (webview_flutter_android). Skip it.
for root in (Path("android/build.gradle.kts"), Path("android/build.gradle")):
    if root.exists():
        r = root.read_text()
        if "lintVital" not in r:
            if root.suffix == ".kts":
                r += """
subprojects {
    tasks.configureEach {
        if (name.startsWith("lintVital")) enabled = false
    }
}
"""
            else:
                r += """
subprojects {
    tasks.configureEach { task ->
        if (task.name.startsWith("lintVital")) task.enabled = false
    }
}
"""
            root.write_text(r)
            print(f"Disabled release lint in {root}")
        break

print(f"Patched {f} (release signing: {'yes' if signed else 'no, debug key'})")
if signed and "signingConfigs.getByName(\"release\")" not in s and "signingConfigs.release" not in s:
    sys.exit("Couldn't switch the release build to the release key")
