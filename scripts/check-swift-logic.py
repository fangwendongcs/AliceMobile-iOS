#!/usr/bin/env python3
"""Compile/test real business sources on macOS without resolving Rive or booting iOS.

This is a logic/transport-fixture check, NOT an iOS build, UI, network or audio test.
Build products and SwiftPM caches live in an owned temporary directory.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / "AliceMobile/AliceMobile"
with tempfile.TemporaryDirectory(prefix="alice-swift-logic-") as temporary:
    package = Path(temporary)
    source = package / "Sources/AliceMobile"
    tests = package / "Tests/AliceMobileTests"
    source.mkdir(parents=True)
    tests.mkdir(parents=True)
    for folder in ("Models", "Services", "Stores", "ViewModels"):
        for item in (app / folder).glob("*.swift"):
            shutil.copyfile(item, source / item.name)
    shutil.copyfile(app / "Views/RiveAvatarStateMachine.swift", source / "RiveAvatarStateMachine.swift")
    # Extract unchanged value types; rendering/UI/Rive is explicitly outside this check.
    avatar = (app / "Views/AvatarRendering.swift").read_text()
    values = avatar[avatar.index("enum AvatarRendererPreference:"):avatar.index("protocol AvatarRendering")]
    (source / "AvatarValues.swift").write_text("import Foundation\n" + values)
    for item in (root / "AliceMobile/AliceMobileTests").glob("*.swift"):
        shutil.copyfile(item, tests / item.name)
    (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AliceMobileLogic", platforms: [.macOS(.v15)], targets: [
    .target(name: "AliceMobile", swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances"), .enableUpcomingFeature("MemberImportVisibility")]),
    .testTarget(name: "AliceMobileTests", dependencies: ["AliceMobile"], swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances"), .enableUpcomingFeature("MemberImportVisibility")])
])
''')
    print("macOS logic/fixture tests only; no iOS/Rive build, live backend or real speech.", flush=True)
    environment = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(package / "module-cache"),
                       SWIFTPM_MODULECACHE_OVERRIDE=str(package / "module-cache"),
                       ALICE_CONTRACT_FIXTURE_PATH=str(root / "docs/contracts/fixtures/canonical-contracts.v1.json"))
    result = subprocess.run(["swift", "test", "--disable-sandbox", "--package-path", temporary,
                             "--cache-path", str(package / "cache"), "--scratch-path", str(package / "build"),
                             "-Xswiftc", "-module-cache-path", "-Xswiftc", str(package / "module-cache")], env=environment)
    raise SystemExit(result.returncode)
