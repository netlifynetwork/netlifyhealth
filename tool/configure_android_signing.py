import base64
import os
import re
from pathlib import Path

def required(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise SystemExit(f"Missing required GitHub Actions secret: {name}")
    return value

root = Path(__file__).resolve().parents[1]
android = root / "android"
app = android / "app"
keystore_bytes = base64.b64decode(required("ANDROID_KEYSTORE_BASE64"), validate=True)
if len(keystore_bytes) < 1000:
    raise SystemExit("Android keystore secret does not look like a valid keystore.")

keystore_name = "netlify-health-upload.jks"
(app / keystore_name).write_bytes(keystore_bytes)
properties = {
    "storePassword": required("ANDROID_KEYSTORE_PASSWORD"),
    "keyPassword": required("ANDROID_KEY_PASSWORD"),
    "keyAlias": required("ANDROID_KEY_ALIAS"),
    "storeFile": keystore_name,
}
(android / "key.properties").write_text(
    "\n".join(f"{key}={value}" for key, value in properties.items()) + "\n",
    encoding="utf-8",
)

kts = app / "build.gradle.kts"
groovy = app / "build.gradle"
if kts.exists():
    path = kts
    content = path.read_text(encoding="utf-8")
    imports = "import java.io.FileInputStream\nimport java.util.Properties\n\n"
    if "val keystoreProperties = Properties()" not in content:
        content = imports + content
        marker = "android {"
        if marker not in content:
            raise SystemExit("Could not find android block in build.gradle.kts")
        setup = (
            'val keystoreProperties = Properties()\n'
            'val keystorePropertiesFile = rootProject.file("key.properties")\n'
            'if (keystorePropertiesFile.exists()) {\n'
            '    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n'
            '}\n\n'
        )
        content = content.replace(marker, setup + marker, 1)
    if 'create("release")' not in content:
        marker = "    buildTypes {"
        signing = (
            '    signingConfigs {\n'
            '        create("release") {\n'
            '            keyAlias = keystoreProperties["keyAlias"] as String\n'
            '            keyPassword = keystoreProperties["keyPassword"] as String\n'
            '            storeFile = file(keystoreProperties["storeFile"] as String)\n'
            '            storePassword = keystoreProperties["storePassword"] as String\n'
            '        }\n'
            '    }\n\n'
        )
        if marker not in content:
            raise SystemExit("Could not find buildTypes block in build.gradle.kts")
        content = content.replace(marker, signing + marker, 1)
    match = re.search(r'(getByName\("release"\)|release)\s*\{', content)
    if not match:
        raise SystemExit("Could not find release build type in build.gradle.kts")
    tail = content[match.end():]
    if "signingConfig = signingConfigs.getByName" not in tail[:300]:
        content = content[:match.end()] + '\n            signingConfig = signingConfigs.getByName("release")' + content[match.end():]
    path.write_text(content, encoding="utf-8")
elif groovy.exists():
    path = groovy
    content = path.read_text(encoding="utf-8")
    setup = (
        "def keystoreProperties = new Properties()\n"
        "def keystorePropertiesFile = rootProject.file('key.properties')\n"
        "if (keystorePropertiesFile.exists()) {\n"
        "    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n"
        "}\n\n"
    )
    if "def keystoreProperties = new Properties()" not in content:
        content = setup + content
    signing = (
        "    signingConfigs {\n"
        "        release {\n"
        "            keyAlias keystoreProperties['keyAlias']\n"
        "            keyPassword keystoreProperties['keyPassword']\n"
        "            storeFile file(keystoreProperties['storeFile'])\n"
        "            storePassword keystoreProperties['storePassword']\n"
        "        }\n"
        "    }\n"
    )
    if "signingConfigs {" not in content:
        content = content.replace("android {", "android {\n" + signing, 1)
    match = re.search(r"buildTypes\s*\{[\s\S]*?\brelease\s*\{", content)
    if not match:
        raise SystemExit("Could not find release build type in build.gradle")
    insert_at = match.end()
    if "signingConfig signingConfigs.release" not in content[insert_at:insert_at + 300]:
        content = content[:insert_at] + "\n            signingConfig signingConfigs.release" + content[insert_at:]
    path.write_text(content, encoding="utf-8")
else:
    raise SystemExit("No Android app Gradle file found after flutter create.")

print("Android release signing configured from repository secrets.")
