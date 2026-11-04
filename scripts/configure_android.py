"""Configure the locally installed Android tools; no downloads or signing keys."""

import argparse
import json
import os
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--java-home", type=Path, default=os.environ.get("JAVA_HOME"))
    parser.add_argument("--android-sdk", type=Path,
                        default=os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME"))
    parser.add_argument("--build-tools-version", default="35.0.0")
    parser.add_argument("--platform", default="android-35")
    parser.add_argument("--build-tools", type=Path, help="Explicit build-tools directory")
    parser.add_argument("--android-jar", type=Path, help="Explicit platform android.jar")
    args = parser.parse_args()
    if args.java_home is None:
        parser.error("set JAVA_HOME or pass --java-home (JDK 17 is the tested version)")
    if args.android_sdk is None and (args.build_tools is None or args.android_jar is None):
        parser.error("set ANDROID_SDK_ROOT / --android-sdk, or pass both --build-tools and --android-jar")

    java = args.java_home.resolve()
    build_tools = (args.build_tools or args.android_sdk / "build-tools" / args.build_tools_version).resolve()
    android_jar = (args.android_jar or args.android_sdk / "platforms" / args.platform / "android.jar").resolve()
    suffix = ".exe" if os.name == "nt" else ""
    required = [java / "bin" / (name + suffix) for name in ("java", "javac", "keytool")]
    required += [build_tools / (name + suffix) for name in ("aapt2", "zipalign")]
    required += [build_tools / "lib" / "d8.jar", build_tools / "lib" / "apksigner.jar", android_jar]
    for file in required:
        if not file.is_file():
            parser.error(f"required tool not found: {file}")

    output = ROOT / "build" / "android_toolchain" / "paths.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps({"java_home": str(java), "build_tools": str(build_tools),
                                  "android_jar": str(android_jar)}, indent=2) + "\n", encoding="utf-8")
    print("Android tool configuration written to build/android_toolchain/paths.json")


if __name__ == "__main__":
    main()
