#!/usr/bin/env python3
"""Executable repository invariants & negative-control self-tests for Ballast.

Owns: deterministic structural checks replacing prose guardrails in AGENTS.md.
Excludes: heavy builds or integration suites (invoked separately via repo test commands).

Pipeline:
  discover tracked files -> run scoped checks -> JSON or human scorecard (0=ok, 1=fail, 2=usage)
"""

from __future__ import annotations

import argparse
import ast
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Callable
from xml.parsers.expat import ExpatError


def run_cmd(argv: list[str], *, cwd: Path | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        argv,
        cwd=str(cwd) if cwd else None,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def git_tracked_files(root: Path) -> list[str]:
    res = run_cmd(["git", "-C", str(root), "ls-files", "-coz", "--exclude-standard"])
    if res.returncode == 0:
        return sorted(p for p in res.stdout.split("\0") if p)
    return sorted(str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and ".git" not in p.parts)


def check_script_syntax(root: Path) -> tuple[str, str]:
    errors: list[str] = []
    counts = {"sh": 0, "py": 0, "json": 0}
    for rel in git_tracked_files(root):
        p = root / rel
        if not p.is_file() or p.is_symlink() or "third_party" in Path(rel).parts:
            continue
        if rel.endswith(".sh"):
            counts["sh"] += 1
            r = run_cmd(["bash", "-n", str(p)])
            if r.returncode != 0:
                errors.append(f"{rel}: {(r.stderr or r.stdout).strip()}")
        elif rel.endswith(".py"):
            counts["py"] += 1
            try:
                ast.parse(p.read_text(encoding="utf-8", errors="replace"), filename=rel)
            except SyntaxError as exc:
                errors.append(f"{rel}:{exc.lineno}: {exc.msg}")
        elif rel.endswith(".json"):
            counts["json"] += 1
            try:
                json.loads(p.read_text(encoding="utf-8", errors="replace"))
            except json.JSONDecodeError as exc:
                errors.append(f"{rel}: {exc}")
    if errors:
        return "fail", "; ".join(errors[:5])
    return "pass", f"syntax ok ({counts['sh']} .sh, {counts['py']} .py, {counts['json']} .json)"


def check_docs(root: Path) -> tuple[str, str]:
    gate = root / "scripts" / "check-docs.sh"
    if not gate.is_file():
        return "fail", "missing scripts/check-docs.sh -> run `aos gates sync`"
    r = run_cmd(["bash", str(gate), "--root", str(root)])
    if r.returncode != 0:
        return "fail", (r.stderr or r.stdout).strip()
    return "pass", r.stdout.strip()


def check_private(root: Path) -> tuple[str, str]:
    gate = root / "scripts" / "check-private.sh"
    if not gate.is_file():
        return "fail", "missing scripts/check-private.sh -> run `aos gates sync`"
    r = run_cmd(["bash", str(gate), "--root", str(root)])
    if r.returncode != 0:
        return "fail", (r.stdout + "\n" + r.stderr).strip()
    return "pass", r.stdout.strip()


def check_dead_code(root: Path) -> tuple[str, str]:
    gate = root / "scripts" / "check-dead-code.sh"
    if not gate.is_file():
        return "fail", "missing scripts/check-dead-code.sh -> run `aos gates sync`"
    r = run_cmd(["bash", str(gate), "--root", str(root)])
    if r.returncode != 0:
        return "fail", (r.stdout + "\n" + r.stderr).strip()
    return "pass", r.stdout.strip()


def check_makefile_fail_closed(root: Path) -> tuple[str, str]:
    mk = root / "Makefile"
    if not mk.is_file():
        return "pass", "no Makefile"
    hits = [
        idx
        for idx, line in enumerate(mk.read_text(encoding="utf-8", errors="replace").splitlines(), 1)
        if re.search(r"Skipping\b", line, re.IGNORECASE) and not re.search(r"\bexit\s+[1-9]", line)
    ]
    if hits:
        return "fail", f"silent skip in Makefile line(s) {hits} -> fail closed with non-zero exit"
    return "pass", "Makefile fail-closed"


def check_xcconfig_override_order(root: Path) -> tuple[str, str]:
    assign_re = re.compile(r"^\s*(?:[A-Z0-9_]*BUNDLE_ID_PREFIX|DEVELOPMENT_TEAM)\s*=")
    include_re = re.compile(r'^\s*#include\??\s+"[^"]*LocalSigning\.xcconfig"')
    violations: list[str] = []
    checked = 0
    for rel in git_tracked_files(root):
        if not rel.endswith(".xcconfig") or rel.endswith(".example"):
            continue
        p = root / rel
        if not p.is_file() or p.is_symlink():
            continue
        checked += 1
        last_assign = 0
        last_include = 0
        for idx, raw in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            line = raw.split("//", 1)[0]
            if assign_re.match(line):
                last_assign = idx
            elif include_re.match(line):
                last_include = idx
        if last_assign and last_include and last_include < last_assign:
            violations.append(
                f"{rel}: LocalSigning.xcconfig included at line {last_include} before default assignment at line {last_assign}"
            )
    if violations:
        return (
            "fail",
            "; ".join(violations[:5])
            + " -> move #include? LocalSigning.xcconfig after default prefix/team assignments so local overrides win",
        )
    return "pass", f"xcconfig override order ok ({checked} .xcconfig files)"


# Exact product and import boundaries. Test targets do not ship in the app.
OFFLINE_MODULES = {
    "apps/tare/Sources": {"BulkheadCore", "BulkheadSignals", "BulkheadUI", "Charts", "CoreBluetooth",
                         "Foundation", "HealthKit", "Observation", "SwiftUI", "UIKit", "UserNotifications"},
    "apps/gram/Gram": {"AppIntents", "BulkheadUI", "Charts", "Foundation",
                       "HealthKit", "Observation", "SwiftData", "SwiftUI", "UIKit", "UserNotifications", "WidgetKit"},
    "apps/gram/GramWidget": {"AppIntents", "BulkheadUI", "Foundation", "SwiftUI", "WidgetKit"},
    "packages/BulkheadCore/Sources/BulkheadCore": {"Foundation", "Security"},
    "packages/BulkheadCore/Sources/BulkheadSignals": {"Foundation"},
    "packages/BulkheadUI/Sources/BulkheadUI": {"BulkheadCore", "Foundation", "SwiftUI"},
}
SWIFT_IMPORT = re.compile(r"\bimport\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func|operator)\s+)?(\w+)")
OFFLINE_API = re.compile(
    r"\b(?:Network|CloudKit|AuthenticationServices|CFNetwork|FoundationNetworking|NWConnection\w*|NWListener|"
    r"(?:NS)?URL(?:Session\w*|Request|Connection|Protocol|Cache)|NSUbiquitousKeyValueStore|"
    r"CKContainer|CKDatabase|NSPersistentCloudKitContainer|urlForUbiquityContainerIdentifier|"
    r"(?:NS)?(?:Data|String)\s*(?:\.\s*init\s*)?\(\s*contentsOf(?=\s*:)|"
    r"socket|dlopen\w*|dlsym|dlclose|dladdr|NSClassFromString|NSSelectorFromString|"
    r"objc_\w+|class_get\w+|CFBundle\w*|_silgen_name|_dlsym|_dyld_\w+|_typeByName|unsafeBitCast)\b"
)
SIGNALS_API = re.compile(
    r"\b(?:Security|HealthKit|WorkoutKit|(?:NS)?(?:FileManager|UserDefaults|Bundle|ProcessInfo|FileHandle|"
    r"FileWrapper|InputStream|OutputStream|URL|URLComponents)|NotificationCenter|withContentsOfFile|"
    r"getenv|fopen|NSHomeDirectory|NSTemporaryDirectory)\b"
)


def swift_code(source: str, *, strip_strings: bool = True) -> str:
    """Retain Swift code, including interpolations, with whitespace between separated tokens."""
    code: list[str] = []

    def block_comment(i: int) -> int:
        depth = 1
        while i < len(source):
            if source.startswith("/*", i):
                depth += 1
                i += 2
            elif source.startswith("*/", i):
                depth -= 1
                i += 2
                if not depth:
                    return i
            else:
                i += 1
        raise ValueError("unterminated Swift block comment")

    def string(i: int, hashes: str) -> int:
        quotes = '"""' if source.startswith('"""', i) else '"'
        end, escape = quotes + hashes, "\\" + hashes
        start_literal = i - len(hashes)
        i += len(quotes)
        while i < len(source):
            if source.startswith(end, i):
                after = i + len(end)
                if not strip_strings:
                    code.append(source[start_literal:after])
                return after
            if source.startswith(escape, i):
                i += len(escape)
                if source.startswith("(", i):
                    if strip_strings:
                        code.append("(")
                        i = scan(i + 1, interpolation=True)
                    else:
                        # Advance past nested interpolation while preserving full literal slice.
                        depth = 1
                        i += 1
                        while i < len(source) and depth:
                            if source[i] == "(":
                                depth += 1
                            elif source[i] == ")":
                                depth -= 1
                            i += 1
                else:
                    i += 1  # Escaped quote, backslash or other escape.
            else:
                i += 1
        raise ValueError("unterminated Swift string")

    def scan(i: int, interpolation: bool = False) -> int:
        depth = 1 if interpolation else 0
        while i < len(source):
            if source.startswith("//", i):
                i = source.find("\n", i)
                if i < 0:
                    break
            elif source.startswith("/*", i):
                code.append(" ")
                i = block_comment(i + 2)
            elif source[i] in '#"':
                start = i
                while source.startswith("#", i):
                    i += 1
                if source.startswith('"', i):
                    if strip_strings:
                        code.append(" ")
                    i = string(i, source[start:i])
                    if strip_strings:
                        code.append(" ")
                else:
                    code.append(source[start:i])  # e.g. #if, #available
            else:
                char = source[i]
                code.append(char)
                i += 1
                if interpolation and char == "(":
                    depth += 1
                elif interpolation and char == ")":
                    depth -= 1
                    if not depth:
                        return i
        if interpolation:
            raise ValueError("unterminated Swift interpolation")
        return len(source)

    scan(0)
    return "".join(code)


def check_offline_features_zero_network(root: Path) -> tuple[str, str]:
    # Scan the actual source roots, including newly restored files outside the index.
    try:
        return check_feature_sources(root)
    except (OSError, ValueError) as exc:
        return "fail", f"invalid offline source tree: {exc}"


NATIVE_CODE = {".m", ".mm", ".c", ".cc", ".cpp", ".h", ".a", ".dylib", ".framework", ".xcframework"}


def check_feature_sources(root: Path) -> tuple[str, str]:
    count = 0
    for rel, allowed in OFFLINE_MODULES.items():
        directory = root / rel
        files = []
        for path in sorted(directory.rglob("*")):
            if path.is_symlink() or path.suffix.lower() in NATIVE_CODE:
                return "fail", f"unexpected offline source or library: {path.relative_to(root)}"
            if path.suffix.lower() == ".swift":
                files.append(path)
        if not files or directory.resolve() != directory:
            return "fail", f"missing or redirected Swift source tree: {rel}"
        for path in files:
            if path.resolve() != path or not path.is_file():
                return "fail", f"invalid Swift source: {path}"
            count += 1
            code = swift_code(path.read_text(encoding="utf-8"))
            for match in re.finditer(r"\bimport\b", code):
                module = SWIFT_IMPORT.match(code, match.start())
                if not module or module[1] not in allowed:
                    name = module[1] if module else "<unrecognized>"
                    return "fail", f"{path.relative_to(root)}: forbidden import {name}"
            forbidden = OFFLINE_API.search(code)
            if directory.name == "BulkheadSignals":
                forbidden = forbidden or SIGNALS_API.search(code)
            if forbidden:
                return "fail", f"{path.relative_to(root)}: forbidden API {forbidden[0]}"
    return "pass", f"Gram, GramWidget, Tare and shared libraries offline ({count} Swift files)"


def resolved_json(command: list[str], directory: Path) -> Any:
    result = run_cmd(command, cwd=directory)
    if result.returncode != 0:
        raise ValueError(f"cannot resolve {directory.name} via {command[0]} (exit {result.returncode})")
    return json.loads(result.stdout)


def load_feature_project(app: Path) -> dict[str, Any]:
    project = resolved_json(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(ARGF.read))", "project.yml"], app,
    )
    if ("include" in project or "targetTemplates" in project or "settingGroups" in project
            or any("templates" in t or "configFiles" in t for t in project["targets"].values())):
        raise ValueError(f"Unexpected project include or templates in {app.name}")
    if re.search(r'"(?:OTHER_LDFLAGS|OTHER_SWIFT_FLAGS|preBuildScripts|postCompileScripts|postBuildScripts|buildToolPlugins)',
                 json.dumps(project)):
        raise ValueError(f"Unexpected linking or scripts in {app.name}")
    if project["configFiles"] != {kind: "../../Config/Base.xcconfig" for kind in ("Debug", "Release")}:
        raise ValueError(f"Unexpected shared configuration in {app.name}")
    return project


def verify_feature_package_static(root: Path, name: str, graph: dict[str, list[str]]) -> None:
    pkg_dir = root / "packages" / name
    manifest = pkg_dir / "Package.swift"
    if pkg_dir.resolve() != pkg_dir or manifest.is_symlink() or not manifest.is_file():
        raise ValueError(f"{name} Package.swift missing or symlinked")
    if list(pkg_dir.glob("Package@*.swift")):
        raise ValueError(f"{name} cannot use versioned Package@*.swift override")
    code = swift_code(manifest.read_text(encoding="utf-8"), strip_strings=False)
    # Validate each production target individually so diagnostics name the offending target.
    for target, expected_deps in graph.items():
        if expected_deps:
            dep_list = ", ".join(f'"{d}"' for d in expected_deps)
            expected_call = f'.target(name: "{target}", dependencies: [{dep_list}])'
        else:
            expected_call = f'.target(name: "{target}")'
        target_calls = re.findall(rf'\.target\s*\(\s*name\s*:\s*"{re.escape(target)}"[^)]*\)', code)
        if len(target_calls) != 1 or re.sub(r"\s+", " ", target_calls[0]).strip() != expected_call:
            raise ValueError(f"{target} target dependencies, source layout or build settings changed")
    # Strict full-manifest token equality prevents extra targets, products, dependencies, or top-level code.
    tokens = lambda s: re.findall(r'"[^"\n]*"|\w+|[^\s]', s)
    if name == "BulkheadCore":
        expected = """import PackageDescription
let package = Package(
    name: "BulkheadCore",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "BulkheadCore", targets: ["BulkheadCore"]),
        .library(name: "BulkheadSignals", targets: ["BulkheadSignals"])
    ],
    targets: [
        .target(name: "BulkheadCore"),
        .target(name: "BulkheadSignals"),
        .testTarget(name: "BulkheadSignalsTests", dependencies: ["BulkheadSignals"]),
        .testTarget(name: "BulkheadCoreTests", dependencies: ["BulkheadCore"])
    ]
)"""
    elif name == "BulkheadUI":
        expected = """import PackageDescription
let package = Package(
    name: "BulkheadUI",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "BulkheadUI", targets: ["BulkheadUI"])
    ],
    dependencies: [
        .package(path: "../BulkheadCore")
    ],
    targets: [
        .target(name: "BulkheadUI", dependencies: ["BulkheadCore"]),
        .testTarget(name: "BulkheadUITests", dependencies: ["BulkheadUI"])
    ]
)"""
    else:
        raise ValueError(f"unexpected package {name}")
    if tokens(code) != tokens(expected):
        raise ValueError(f"{name} manifest differs from allowed static closure")


def verify_feature_package(root: Path, name: str, graph: dict[str, list[str]]) -> None:
    if not shutil.which("swift"):
        verify_feature_package_static(root, name, graph)
        return
    package = resolved_json(["swift", "package", "dump-package"], root / "packages" / name)
    deps = package["dependencies"]
    if name == "BulkheadUI":
        if len(deps) != 1 or deps[0]["fileSystem"][0]["path"] != str(root / "packages/BulkheadCore"):
            raise ValueError("BulkheadUI requires only local BulkheadCore")
    elif deps:
        raise ValueError("BulkheadCore must have no package dependencies")
    products = {p["name"]: p["targets"] for p in package["products"] if "library" in p["type"]}
    if (products != {n: [n] for n in graph} or len(package["products"]) != len(graph)
            or any(p.get("settings") for p in package["products"])):
        raise ValueError(f"{name} library products changed")
    targets = {t["name"]: t for t in package["targets"] if t["type"] != "test"}
    if set(targets) != set(graph):
        raise ValueError(f"{name} production targets changed")
    for target, expected in graph.items():
        t = targets[target]
        if (t["type"] != "regular" or t["dependencies"] != [{"byName": [n, None]} for n in expected]
                or any(t.get(k) for k in ("path", "sources", "settings", "pluginUsages", "resources", "exclude"))):
            raise ValueError(f"{target} target dependencies, source layout or build settings changed")


BUNDLE_PREFIX = "$(BULKHEAD_BUNDLE_ID_PREFIX)"
GRAM_GROUP = f"group.{BUNDLE_PREFIX}.gram"
TARE_HANDOFF = f"$(AppIdentifierPrefix){BUNDLE_PREFIX}.tare-handoff"
APP_GROUPS = "com.apple.security.application-groups"
HEALTH = "com.apple.developer.healthkit"
KEYCHAIN_GROUPS = ["$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)", TARE_HANDOFF]


def verify_target_storage(app: Path, name: str, target: dict[str, Any]) -> None:
    settings = target["settings"]["base"]
    if name == "Tare":
        # Tare generates its plist and entitlement file from project.yml.
        if (target["entitlements"]["path"] != "Tare.entitlements" or target["info"]["path"] != "Info.plist"
                or "CODE_SIGN_ENTITLEMENTS" in settings or "INFOPLIST_FILE" in settings):
            raise ValueError("Unexpected Tare generated files")
        entitlements = target["entitlements"]["properties"]
        info = target["info"]["properties"]
        if (entitlements != {HEALTH: True, HEALTH + ".access": [], "keychain-access-groups": KEYCHAIN_GROUPS}
                or info.get("TareHandoffGroup") != TARE_HANDOFF or info.get("UIBackgroundModes") != ["bluetooth-central"]):
            raise ValueError("Tare must keep its local handoff and Bluetooth restoration")
    else:
        profile = "Ballast.entitlements" if name == "Ballast" else f"{name}/{name}.entitlements"
        plist = "Resources/Info.plist" if name == "Ballast" else f"{name}/Info.plist"
        if ("entitlements" in target or "info" in target or settings["CODE_SIGN_ENTITLEMENTS"] != profile
                or settings["INFOPLIST_FILE"] != plist):
            raise ValueError(f"Unexpected {name} project entitlements or Info.plist")
        entitlements = plistlib.loads((app / profile).read_bytes())
        info = plistlib.loads((app / plist).read_bytes())
        if name == "Ballast":
            if (entitlements.get(HEALTH) is not True or entitlements.get(APP_GROUPS) != [GRAM_GROUP]
                    or entitlements.get("keychain-access-groups") != KEYCHAIN_GROUPS
                    or info.get("TareHandoffGroup") != TARE_HANDOFF
                    or entitlements.get("com.apple.developer.icloud-container-identifiers") != ["iCloud.$(PRODUCT_BUNDLE_IDENTIFIER)"]
                    or entitlements.get("com.apple.developer.ubiquity-container-identifiers") != ["iCloud.$(PRODUCT_BUNDLE_IDENTIFIER)"]):
                raise ValueError("Ballast.entitlements must preserve Health, iCloud, Gram and Tare handoff")
            if ("bluetooth-central" in info.get("UIBackgroundModes", [])
                    or {"NSBluetoothAlwaysUsageDescription", "ChatGPTClientID", "ChatGPTCallbackURL",
                        "NutritionAppGroup", "NutritionICloudContainer"}.intersection(info)):
                raise ValueError("Retired Ballast integration in Info.plist")
        else:
            allowed = {APP_GROUPS: [GRAM_GROUP]}
            if name == "Gram":
                allowed.update({HEALTH: True, HEALTH + ".access": []})
            if entitlements != allowed or info.get("GramAppGroup") != GRAM_GROUP:
                raise ValueError(f"{name} must use the original food group without cloud access")
    if name != "Ballast" and ("NSAppTransportSecurity" in info or "NSUbiquitousContainers" in info):
        raise ValueError(f"{name} cannot request network or cloud access")


# These are the only source roots the scanner covers. Extra roots could pull in sibling code.
APP_SOURCES = {
    "Ballast": [{"path": "Sources"}, {"path": "Resources/Assets.xcassets"}, {"path": "Resources/PrivacyInfo.xcprivacy"}],
    "Gram": [{"path": "Gram", "excludes": ["Info.plist", "Gram.entitlements"]}],
    "GramWidget": [{"path": "GramWidget", "excludes": ["Info.plist", "GramWidget.entitlements"]},
                   {"path": "Gram/Shared"}, {"path": "Gram/Extensions"}],
    "Tare": [{"path": "Sources"}, {"path": "Resources"}],
}


def verify_project(root: Path, name: str) -> None:
    app = root / "apps" / name.lower()
    project = load_feature_project(app)
    packages = ["BulkheadUI"] if name == "Gram" else ["BulkheadCore", "BulkheadUI"]
    if name == "Ballast":
        packages.append("BulkheadHealth")
    if project["packages"] != {p: {"path": f"../../packages/{p}"} for p in packages}:
        raise ValueError(f"Unexpected {name} packages")
    products = [name, "GramWidget"] if name == "Gram" else [name]
    expected = {*products, f"{name}Tests"}
    if name == "Ballast":
        expected.add("BallastUITests")
    if set(project["targets"]) != expected:
        raise ValueError(f"Unexpected {name} targets")
    if any(p.is_symlink() or p.suffix.lower() in NATIVE_CODE | {".swift"} for p in (app / "Resources").rglob("*")):
        raise ValueError(f"Unexpected source inside {name} resources")
    for product in products:
        target = project["targets"][product]
        settings = target["settings"]["base"]
        widget = product == "GramWidget"
        suffix = "gram.widget" if widget else name.lower()
        if (settings["PRODUCT_BUNDLE_IDENTIFIER"] != f"{BUNDLE_PREFIX}.{suffix}"
                or target["type"] != ("app-extension" if widget else "application")):
            raise ValueError(f"Unexpected {product} identity")
        deps = [{"package": p, "product": p} for p in packages]
        if product == "Tare":
            deps.append({"package": "BulkheadCore", "product": "BulkheadSignals"})
        if product == "Gram":
            deps.append({"target": "GramWidget", "embed": True})
        if len(deps) != len(target["dependencies"]) or any(dep not in target["dependencies"] for dep in deps):
            raise ValueError(f"{product} dependencies changed")
        if target["sources"] != APP_SOURCES[product]:
            raise ValueError(f"Unexpected {product} sources")
        verify_target_storage(app, product, target)


def verify_bridge_sources(root: Path) -> None:
    app = root / "apps/ballast"
    for retired in ("Scale", "Nutrition", "NutritionWidget", "Sources/AI", "Resources/ExerciseArt"):
        if (app / retired).exists():
            raise ValueError(f"Retired Ballast module: {retired}")
    # Old record types remain available for decoding. The app must not regain the clients.
    forbidden = re.compile(r"\b(?:BallastMCPCore|EmbeddedAgent|BallastAIService|ChatGPTClient|HevyClient|"
                           r"CoreBluetooth|ScaleEngine|ScaleRuntime|NutritionRuntime|WidgetKit|SwiftData)\b")
    for directory in (app / "Sources", root / "packages/BulkheadHealth/Sources"):
        files = list(directory.rglob("*.swift"))
        if not files or directory.resolve() != directory:
            raise ValueError(f"Missing or redirected bridge sources: {directory.relative_to(root)}")
        for path in files:
            hit = forbidden.search(swift_code(path.read_text(encoding="utf-8")))
            if hit:
                raise ValueError(f"Retired Ballast dependency in {path.name}: {hit[0]}")


def check_feature_closure(root: Path) -> tuple[str, str]:
    """Validate each XcodeGen product and both transitive offline packages."""
    try:
        for name in ("Ballast", "Gram", "Tare"):
            verify_project(root, name)
        verify_bridge_sources(root)
        verify_feature_package(root, "BulkheadCore", {"BulkheadCore": [], "BulkheadSignals": []})
        verify_feature_package(root, "BulkheadUI", {"BulkheadUI": ["BulkheadCore"]})
        status, detail = check_feature_sources(root)
        return (status, detail) if status != "pass" else ("pass", "Ballast, Gram, GramWidget, Tare target and package boundaries")
    except (OSError, ValueError, KeyError, TypeError, AttributeError, IndexError, ExpatError, plistlib.InvalidFileException) as exc:
        return "fail", f"invalid app dependency closure: {exc}"


def feature_closure_controls(root: Path, fixture: Path) -> list[str]:
    """One defect per probe. A missing input or broken parser cannot satisfy a control."""
    errors = []
    for rel in ("apps/ballast/project.yml", "apps/ballast/Ballast.entitlements", "apps/ballast/Resources/Info.plist",
                "apps/gram/project.yml", "apps/gram/Gram/Gram.entitlements", "apps/gram/Gram/Info.plist",
                "apps/gram/GramWidget/GramWidget.entitlements", "apps/gram/GramWidget/Info.plist",
                "apps/tare/project.yml", "packages/BulkheadCore/Package.swift", "packages/BulkheadUI/Package.swift"):
        path = fixture / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes((root / rel).read_bytes())
    for rel in (*OFFLINE_MODULES, "apps/ballast/Sources", "packages/BulkheadHealth/Sources"):
        directory = fixture / rel
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "Clean.swift").write_text("import Foundation\n")
    status, detail = check_feature_closure(fixture)
    if status != "pass":
        return [f"valid Ballast fixture rejected: {detail}"]

    # Exercise the same source scanner without re-evaluating manifests for every token.
    probe = fixture / "packages/BulkheadCore/Sources/BulkheadSignals/Probe.swift"
    probe.write_text('let a = "/*"; import Security; let b = "*/"\n')
    status, detail = check_feature_closure(fixture)
    if status != "fail" or "forbidden import Security" not in detail:
        errors.append(f"string delimiters hid a real import: {detail}")

    probe.write_text(r'''func collect(_ items: [Int]) -> [Int] {
    var all: [Int] = []
    all.append(contentsOf: items)
    return all
}
let label = "Network"
let n = 1 // No UserDefaults needed
/* outer /* inner */ import Security */
let escaped = "\"CloudKit\" \\(UserDefaults)"
let multiline = """
import Security \(String("Network"))
"""
let raw = #"Network " /* \#(1 + (2)) \#""#
let block = ##"""
UserDefaults """# \#(Security)
"""##
''')
    status, detail = check_feature_closure(fixture)
    if status != "pass":
        errors.append(f"valid Swift comments, literals or collection operations rejected: {detail}")

    for expression in (r'"\(String(describing: UserDefaults.self))"',
                       r'#"value \#((1 + 2)) \#(UserDefaults.self)"#',
                       '##"""\n\\##("nested \\(UserDefaults.self)")\n"""##'):
        probe.write_text(f"import Foundation\nlet label = {expression}\n")
        status, detail = check_feature_sources(fixture)
        if status != "fail" or "forbidden API UserDefaults" not in detail:
            errors.append(f"missed interpolated API in {expression}: {detail}")
    for name in ("Data", "String", "NSData", "NSString"):
        probe.write_text(f"import Foundation\nlet value = {name}(contentsOf: location)\n")
        status, detail = check_feature_sources(fixture)
        if status != "fail" or "contentsOf" not in detail:
            errors.append(f"missed {name}(contentsOf:): {detail}")

    for module in ("Security", "URLSession", "FileManager", "UserDefaults", "Bundle", "ProcessInfo", "CloudKit", "Network", "AuthenticationServices", "HealthKit",
                   "WorkoutKit", "FoundationNetworking", "SwiftUI", "BulkheadCore"):
        probe.write_text(f"@preconcurrency import {module}\n")
        status, detail = check_feature_sources(fixture)
        if status != "fail" or f"import {module}" not in detail:
            errors.append(f"missed Signals import {module}")
    for symbol in ("URLSession", "dlclose", "dladdr", "unsafeBitCast", "_typeByName", "CloudKit", "Network", "AuthenticationServices", "HealthKit", "WorkoutKit",
                   "Security", "FileManager", "UserDefaults", "Bundle", "ProcessInfo", "dlopen", "dlsym",
                   "NSClassFromString", "NSSelectorFromString", "objc_getClass", "CFBundleLoadExecutable",
                   "NSUbiquitousKeyValueStore", "URLRequest", "NSURLConnection", "_silgen_name"):
        probe.write_text(f"import Foundation\nlet probe = {symbol}.self\n")
        status, detail = check_feature_sources(fixture)
        if status != "fail" or symbol not in detail:
            errors.append(f"missed Signals symbol {symbol}")
    probe.unlink()
    for rel in OFFLINE_MODULES:
        probe = fixture / rel / "Probe.swift"
        probe.write_text("import Foundation; import class Foundation.URLSession\n")
        status, detail = check_feature_sources(fixture)
        if status != "fail" or "URLSession" not in detail:
            errors.append(f"missed scoped URLSession in {rel}")
        probe.write_text("import Network\nlet client = URLSession.shared\n")
        status, detail = check_offline_features_zero_network(fixture)
        if status != "fail" or "forbidden import Network" not in detail:
            errors.append(f"missed direct Network import in {rel}")
        probe.unlink()

    def reject(rel: str, data: bytes, reason: str) -> None:
        path = fixture / rel
        original = path.read_bytes()
        path.write_bytes(data)
        status, detail = check_feature_closure(fixture)
        path.write_bytes(original)
        if status != "fail" or reason not in detail:
            errors.append(f"missed {reason} in {rel}: {detail}")

    project = "apps/ballast/project.yml"
    spec = (fixture / project).read_bytes()
    reject(project, spec.replace(b"product: BulkheadHealth", b"product: BallastMCPCore", 1), "Ballast dependencies")
    reject(project, spec.replace(b"- path: Sources", b"- path: Scale", 1), "Ballast sources")
    for dependency in ("HevyClient", "EmbeddedAgent", "ScaleRuntime", "NutritionRuntime"):
        reject("apps/ballast/Sources/Clean.swift", f"let client = {dependency}()".encode(), "Retired Ballast dependency")
    reject("packages/BulkheadHealth/Sources/Clean.swift", b"struct HevyClient {}", "Retired Ballast dependency")
    for name in ("Gram", "Tare"):
        path = f"apps/{name.lower()}/project.yml"
        text = (fixture / path).read_bytes()
        needle = b"product: BulkheadUI" if name == "Gram" else b"product: BulkheadCore"
        reject(path, text.replace(needle, b"product: BulkheadHealth", 1), f"{name} dependencies")
        for suffix in (["gram", "gram.widget"] if name == "Gram" else ["tare"]):
            reject(path, text.replace(f"{BUNDLE_PREFIX}.{suffix}\n".encode(), b"wrong\n", 1), "identity")
    tare = "apps/tare/project.yml"
    reject(tare, (fixture / tare).read_bytes().replace(b".tare-handoff", b".wrong", 1), "Tare must keep")
    gram = "apps/gram/project.yml"
    reject(gram, (fixture / gram).read_bytes().replace(b"- path: Gram/Shared", b"- path: ../ballast/Sources"),
           "GramWidget sources")
    for target in ("Gram", "GramWidget"):
        field = f"apps/gram/{target}/{target}.entitlements"
        original = plistlib.loads((fixture / field).read_bytes())
        reject(field, plistlib.dumps({**original, APP_GROUPS: []}), f"{target} must use")
        reject(field, plistlib.dumps({**original, "com.apple.developer.icloud-services": ["CloudKit"]}), f"{target} must use")
    reject(project, spec.replace(b"CODE_SIGN_ENTITLEMENTS: Ballast.", b"CODE_SIGN_ENTITLEMENTS: Other."),
           "project entitlements")
    plist = "apps/ballast/Ballast.entitlements"
    original = plistlib.loads((fixture / plist).read_bytes())
    reject(plist, plistlib.dumps({**original, "com.apple.security.application-groups": []}), "Ballast.entitlements")
    for package, target in (("BulkheadCore", "BulkheadSignals"), ("BulkheadUI", "BulkheadUI")):
        rel = f"packages/{package}/Package.swift"
        manifest = (fixture / rel).read_bytes()
        bad = (manifest.replace(b'.target(name: "BulkheadSignals")',
                                b'.target(name: "BulkheadSignals", dependencies: ["BulkheadCore"])')
               if package == "BulkheadCore" else manifest.replace(b'["BulkheadCore"]', b'["BulkheadSignals"]'))
        reject(rel, bad, f"{target} target")
    return errors


def check_ballast_icloud_scope(root: Path) -> tuple[str, str]:
    plist_path = root / "apps" / "ballast" / "Resources" / "Info.plist"
    project_path = root / "apps" / "ballast" / "project.yml"
    if not plist_path.is_file() or not project_path.is_file():
        return "fail", "missing Ballast Info.plist or project.yml"
    try:
        plist = plistlib.loads(plist_path.read_bytes())
    except (ExpatError, plistlib.InvalidFileException, ValueError) as exc:
        return "fail", f"apps/ballast/Resources/Info.plist invalid plist: {exc}"
    containers = plist.get("NSUbiquitousContainers")
    if not isinstance(containers, dict) or set(containers.keys()) != {"BALLAST_ICLOUD_CONTAINER_ID"}:
        return (
            "fail",
            "apps/ballast/Resources/Info.plist must declare NSUbiquitousContainers with sole key "
            "BALLAST_ICLOUD_CONTAINER_ID -> keeps Mac ballast-mcp iCloud sync active without hardcoding a prefix",
        )
    entry = containers.get("BALLAST_ICLOUD_CONTAINER_ID")
    if not isinstance(entry, dict) or entry.get("NSUbiquitousContainerIsDocumentScopePublic") is not True:
        return (
            "fail",
            "NSUbiquitousContainers.BALLAST_ICLOUD_CONTAINER_ID must set NSUbiquitousContainerIsDocumentScopePublic = true "
            "-> prevents macOS bird blocked-app-uninstalled sync stall",
        )
    if entry.get("NSUbiquitousContainerSupportedFolderLevels") != "Any":
        return "fail", "NSUbiquitousContainers must set NSUbiquitousContainerSupportedFolderLevels = Any"
    proj = project_path.read_text(encoding="utf-8", errors="replace")
    if "INFOPLIST_PREPROCESS: YES" not in proj or "BALLAST_ICLOUD_CONTAINER_ID=iCloud.$(BULKHEAD_BUNDLE_ID_PREFIX).ballast" not in proj:
        return (
            "fail",
            "apps/ballast/project.yml must set INFOPLIST_PREPROCESS: YES and "
            "BALLAST_ICLOUD_CONTAINER_ID=iCloud.$(BULKHEAD_BUNDLE_ID_PREFIX).ballast",
        )
    return "pass", "Ballast NSUbiquitousContainers public iCloud Drive scope & preprocess expansion ok"


def selftest_controls(root: Path) -> tuple[str, str]:
    errors: list[str] = []
    with tempfile.TemporaryDirectory() as td:
        errors.extend(feature_closure_controls(root, Path(td).resolve()))
    # 1. Verify bundled check-docs, check-private & check-dead-code negative controls
    for name in ("check-docs.sh", "check-private.sh", "check-dead-code.sh"):
        gate = root / "scripts" / name
        if gate.is_file():
            r = run_cmd(["bash", str(gate), "--self-test"])
            if r.returncode != 0:
                errors.append(f"{name} --self-test failed: {(r.stderr or r.stdout).strip()}")
    # 2. Verify syntax, Makefile & Ballast invariants catch synthetic defects
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "bad.py").write_text("def broken(:\n    pass\n", encoding="utf-8")
        st, _ = check_script_syntax(p)
        if st != "fail":
            errors.append("check_script_syntax missed broken .py")
        (p / "Makefile").write_text("lint:\n\t@echo Skipping.\n", encoding="utf-8")
        st_mk, _ = check_makefile_fail_closed(p)
        if st_mk != "fail":
            errors.append("check_makefile_fail_closed missed silent Skipping")
        # An absent app directory cannot produce a green offline check with zero sources.
        status, _ = check_offline_features_zero_network(p)
        if status != "fail":
            errors.append("offline check accepted empty source trees")
        bad_xc = p / "Config" / "Base.xcconfig"
        bad_xc.parent.mkdir(parents=True, exist_ok=True)
        bad_xc.write_text(
            '#include? "LocalSigning.xcconfig"\nBULKHEAD_BUNDLE_ID_PREFIX = studio.bulkhead.dev\n',
            encoding="utf-8",
        )
        st_xc_bad, _ = check_xcconfig_override_order(p)
        if st_xc_bad != "fail":
            errors.append("check_xcconfig_override_order missed include-before-default")
        bad_xc.write_text(
            'BULKHEAD_BUNDLE_ID_PREFIX = studio.bulkhead.dev\n#include? "LocalSigning.xcconfig"\n',
            encoding="utf-8",
        )
        st_xc_ok, _ = check_xcconfig_override_order(p)
        if st_xc_ok != "pass":
            errors.append("check_xcconfig_override_order false-failed valid include-last xcconfig")
        # 3. Verify ballast-icloud-scope positive and negative controls
        bi_plist = p / "apps" / "ballast" / "Resources" / "Info.plist"
        bi_proj = p / "apps" / "ballast" / "project.yml"
        bi_plist.parent.mkdir(parents=True, exist_ok=True)
        bi_proj.write_text(
            "INFOPLIST_PREPROCESS: YES\n"
            "INFOPLIST_PREPROCESSOR_DEFINITIONS: BALLAST_ICLOUD_CONTAINER_ID=iCloud.$(BULKHEAD_BUNDLE_ID_PREFIX).ballast\n",
            encoding="utf-8",
        )
        bi_plist.write_bytes(plistlib.dumps({"CFBundleName": "Ballast"}))
        if check_ballast_icloud_scope(p)[0] != "fail":
            errors.append("check_ballast_icloud_scope missed missing NSUbiquitousContainers")
        bi_plist.write_bytes(plistlib.dumps({
            "NSUbiquitousContainers": {
                "BALLAST_ICLOUD_CONTAINER_ID": {
                    "NSUbiquitousContainerIsDocumentScopePublic": False,
                    "NSUbiquitousContainerSupportedFolderLevels": "Any",
                }
            }
        }))
        if check_ballast_icloud_scope(p)[0] != "fail":
            errors.append("check_ballast_icloud_scope missed DocumentScopePublic=false")
        bi_plist.write_bytes(plistlib.dumps({
            "NSUbiquitousContainers": {
                "BALLAST_ICLOUD_CONTAINER_ID": {
                    "NSUbiquitousContainerIsDocumentScopePublic": True,
                    "NSUbiquitousContainerSupportedFolderLevels": "Any",
                }
            }
        }))
        if check_ballast_icloud_scope(p)[0] != "pass":
            errors.append("check_ballast_icloud_scope false-failed valid config")
        bi_proj.write_text("INFOPLIST_FILE: Resources/Info.plist\n", encoding="utf-8")
        if check_ballast_icloud_scope(p)[0] != "fail":
            errors.append("check_ballast_icloud_scope missed missing INFOPLIST_PREPROCESS")
    if errors:
        return "fail", "; ".join(errors)
    return "pass", "self-tests ok (docs, private, dead-code, syntax, makefile, xcconfig-override-order, ballast-icloud-scope, offline-features-zero-network, feature-dependency-closure positive and negative controls)"


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify Ballast executable invariants.")
    ap.add_argument("--root", default="", help="Repository root")
    ap.add_argument("--json", action="store_true", help="Emit JSON scorecard")
    ap.add_argument("--self-test", action="store_true", help="Run negative-control self-tests")
    ap.add_argument("--scope", action="append", default=[], help="Comma-separated/repeatable check IDs")
    args = ap.parse_args()

    root = Path(args.root).resolve() if args.root else Path(__file__).resolve().parent.parent
    suite: list[tuple[str, Callable[[Path], tuple[str, str]]]] = [
        ("script-syntax", check_script_syntax),
        ("check-docs", check_docs),
        ("check-private", check_private),
        ("check-dead-code", check_dead_code),
        ("makefile-fail-closed", check_makefile_fail_closed),
        ("xcconfig-override-order", check_xcconfig_override_order),
        ("ballast-icloud-scope", check_ballast_icloud_scope),
        ("feature-dependency-closure", check_feature_closure),
        ("offline-features-zero-network", check_offline_features_zero_network),
    ]
    if args.self_test:
        suite.append(("self-test:controls", selftest_controls))

    if args.scope:
        requested = [tok.strip() for raw in args.scope for tok in raw.split(",") if tok.strip()]
        if not requested:
            ap.error("--scope requires at least one non-empty check ID")
        available = {cid for cid, _ in suite}
        unknown = sorted(set(requested) - available)
        if unknown:
            ap.error(f"unknown --scope check ID(s): {', '.join(unknown)}")
        wanted = set(requested)
        suite = [item for item in suite if item[0] in wanted]

    results: list[dict[str, Any]] = []
    failed = False
    for cid, fn in suite:
        t0 = time.monotonic()
        status, detail = fn(root)
        if status == "fail":
            failed = True
        results.append({"id": cid, "status": status, "duration_ms": int((time.monotonic() - t0) * 1000), "detail": detail})

    if args.json:
        print(json.dumps({"ok": not failed, "root": str(root), "checks": results}, indent=2))
    else:
        for r in results:
            print(f"[{r['status'].upper()}] {r['id']} ({r['duration_ms']}ms): {r['detail']}")
        if failed:
            print("check-invariants: FAILED", file=sys.stderr)
        else:
            print(f"check-invariants: OK ({len(results)} checks)")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
