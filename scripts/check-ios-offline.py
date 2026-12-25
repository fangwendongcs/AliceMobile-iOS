#!/usr/bin/env python3
"""Compile the unmodified SwiftUI fallback and test sources for the iOS Simulator SDK.

No SwiftPM resolution, Xcode project build, simulator boot or test execution.
The application is linked in a temporary directory. Test targets emit objects only.
"""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


PROJECT = Path(__file__).resolve().parents[1] / "AliceMobile"


def project_setting(name):
    project = (PROJECT / "AliceMobile.xcodeproj/project.pbxproj").read_text()
    values = set(re.findall(rf"\b{name}\s*=\s*([0-9.]+);", project))
    if len(values) != 1:
        raise RuntimeError(f"Expected one shared {name} in project.pbxproj")
    return values.pop()


def build(tmp):
    env = {key: os.environ[key] for key in ("PATH", "HOME", "DEVELOPER_DIR") if key in os.environ}
    env.update(TMPDIR=str(tmp), CLANG_MODULE_CACHE_PATH=str(tmp / "clang-cache"))

    def run(args, **kwargs):
        return subprocess.run(args, cwd=tmp, env=env, check=True, timeout=180, text=True, **kwargs)

    def xcrun(*args):
        return Path(run(["/usr/bin/xcrun", "--sdk", "iphonesimulator", *args],
                        stdout=subprocess.PIPE).stdout.strip())

    compiler = xcrun("--find", "swiftc")
    sdk = xcrun("--show-sdk-path")
    developer = xcrun("--show-sdk-platform-path") / "Developer"
    testing_plugins = compiler.parents[1] / "lib/swift/host/plugins/testing"
    deployment = project_setting("IPHONEOS_DEPLOYMENT_TARGET")
    swift_version = project_setting("SWIFT_VERSION").split(".")[0]
    target = f"arm64-apple-ios{deployment}-simulator"
    common = [compiler, "-sdk", sdk, "-target", target, "-swift-version", swift_version,
              "-module-cache-path", tmp / "swift-cache", "-D", "DEBUG", "-parse-as-library",
              "-enable-upcoming-feature", "MemberImportVisibility",
              "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
              "-enable-upcoming-feature", "InferIsolatedConformances", "-Onone"]
    print(f"Offline compile only | {sdk.name} | {target} | Swift {swift_version}", flush=True)

    # Check the same compiler search paths used for the app. A SwiftPM cache
    # entry alone says nothing about which canImport branch the compiler takes.
    run(common + ["-typecheck", "-"], input="""
#if canImport(RiveRuntime)
#error("RiveRuntime is importable; this command cannot certify the SwiftUI fallback.")
#endif
""")
    print("RiveRuntime unavailable to this compiler invocation. Checking the SwiftUI fallback.", flush=True)

    def compile_target(module, flags):
        files = sorted((PROJECT / module).rglob("*.swift"))
        if not files:
            raise RuntimeError(f"No Swift sources found for {module}")
        start = time.monotonic()
        run(common + ["-module-name", module, "-whole-module-optimization"] + flags + files)
        print(f"{module} | {len(files)} sources | {time.monotonic() - start:.2f}s", flush=True)

    app = tmp / "AliceMobile"
    compile_target("AliceMobile", [
        "-default-isolation", "MainActor", "-enable-testing", "-emit-module",
        "-emit-module-path", tmp / "AliceMobile.swiftmodule", "-emit-executable", "-o", app,
    ])
    build_info = run([xcrun("--find", "vtool"), "-show-build", app], stdout=subprocess.PIPE).stdout
    if not re.search(r"\bplatform\s+IOSSIMULATOR\b", build_info):
        raise RuntimeError("Unexpected Mach-O platform for the linked application")
    print("Linked application for IOSSIMULATOR. Compiling test objects without running them.", flush=True)
    for module in ("AliceMobileTests", "AliceMobileUITests"):
        compile_target(module, [
            "-I", tmp, "-F", developer / "Library/Frameworks", "-I", developer / "usr/lib",
            "-plugin-path", testing_plugins, "-emit-object", "-o", tmp / f"{module}.o",
        ])


if __name__ == "__main__":
    if len(sys.argv) != 1:
        sys.exit("Usage: python3 scripts/check-ios-offline.py")
    try:
        with tempfile.TemporaryDirectory(prefix="alice-ios-sdk-") as directory:
            build(Path(directory))
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Offline iOS compile failed: {error}")
    print("Passed: SwiftUI fallback and test compilation only. No Rive build or app/test execution.")
