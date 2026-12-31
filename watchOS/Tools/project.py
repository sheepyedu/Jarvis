#!/usr/bin/env python3
"""Regenerate watchOS/JarvisWatch.xcodeproj for standalone Apple Watch app + WidgetKit complications."""
from pathlib import Path
import hashlib
import json
import os
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / "JarvisWatch.xcodeproj"
TARGET.mkdir(exist_ok=True)
os.chdir(ROOT)


def read_local_xcconfig(path: Path) -> dict:
    values = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.split("//", 1)[0].strip()
        # An SDK selector itself contains "=". Read the assignment after it,
        # and use the device value as the shared app/widget bundle prefix.
        match = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[sdk\s*=\s*watchos\*?\])?\s*=\s*(.+)", line)
        if not match:
            continue
        key, val = match.groups()
        values[key] = val.strip().strip('"')
    return values


LOCAL_CFG = read_local_xcconfig(Path("Signing.local.xcconfig"))
TEAM_ID = (os.environ.get("JARVIS_WATCH_TEAM_ID") or LOCAL_CFG.get("DEVELOPMENT_TEAM", "")).strip()
APP_BUNDLE_ID = (
    os.environ.get("JARVIS_WATCH_BUNDLE_ID")
    or LOCAL_CFG.get("PRODUCT_BUNDLE_IDENTIFIER")
    or "com.jarvis.pulse"
).strip()
WIDGET_BUNDLE_ID = f"{APP_BUNDLE_ID}.widgets"
ICLOUD_CONTAINER = (
    os.environ.get("JARVIS_ICLOUD_CONTAINER")
    or LOCAL_CFG.get("JARVIS_ICLOUD_CONTAINER")
    or f"iCloud.{APP_BUNDLE_ID}"
).strip()
APP_NAME = "MemoraX Work"
WIDGET_NAME = f"{APP_NAME} Widgets"
MARKETING_VERSION = "1.03"
BUILD_VERSION = "72"
WATCHOS_MIN = "11.0"


def sync_plist_and_entitlements(container_id: str) -> None:
    """Xcode expands $(VAR) in plist values, NOT in dictionary keys.
    Keep NSUbiquitousContainers keys and entitlements concrete at project-gen time."""
    for plist_path in (Path("JarvisWatch/Info.plist"), Path("JarvisWatchWidgets/Info.plist")):
        data = plistlib.loads(plist_path.read_bytes())
        data["NSUbiquitousContainers"] = {
            container_id: {
                "NSUbiquitousContainerIsDocumentScopePublic": True,
                "NSUbiquitousContainerName": APP_NAME,
                "NSUbiquitousContainerSupportedFolderLevels": "Any",
            }
        }
        plist_path.write_bytes(plistlib.dumps(data, sort_keys=True))
    for ent_path in (
        Path("JarvisWatch/JarvisWatch.entitlements"),
        Path("JarvisWatchWidgets/JarvisWatchWidgets.entitlements"),
    ):
        ent = plistlib.loads(ent_path.read_bytes())
        ent["com.apple.developer.icloud-container-identifiers"] = [container_id]
        ent["com.apple.developer.ubiquity-container-identifiers"] = [container_id]
        ent["com.apple.developer.icloud-services"] = ["CloudDocuments"]
        ent_path.write_bytes(plistlib.dumps(ent, sort_keys=True))


sync_plist_and_entitlements(ICLOUD_CONTAINER)

objects = {}


def ident(name: str) -> str:
    return hashlib.sha1(name.encode("utf-8")).hexdigest()[:24].upper()


def obj(label: str, isa: str, **props):
    key = ident(label)
    objects[key] = {"isa": isa, **props}
    return key


def group(name: str, refs):
    return obj(f"group:{name}", "PBXGroup", name=name, children=refs, sourceTree="<group>")


def file_ref(path: Path, kind: str):
    key = str(path)
    return obj(f"file:{key}", "PBXFileReference", lastKnownFileType=kind, path=key, sourceTree="<group>")


def build_files(phase_label: str, phase_isa: str, refs_with_settings=None):
    build_refs = []
    for item in (refs_with_settings or []):
        if isinstance(item, tuple):
            ref, settings = item
            bf = obj(f"bf:{phase_label}:{ref}", "PBXBuildFile", fileRef=ref, settings=settings)
        else:
            ref = item
            bf = obj(f"bf:{phase_label}:{ref}", "PBXBuildFile", fileRef=ref)
        build_refs.append(bf)
    return obj(
        f"phase:{phase_label}",
        phase_isa,
        buildActionMask=2147483647,
        files=build_refs,
        runOnlyForDeploymentPostprocessing=0,
    )


def config_list(label: str, configs, default_name="Debug"):
    return obj(
        f"cfglist:{label}",
        "XCConfigurationList",
        buildConfigurations=configs,
        defaultConfigurationIsVisible=0,
        defaultConfigurationName=default_name,
    )


# Collect source files
shared_swift = sorted(Path("SharedCore").glob("*.swift"))
app_swift = sorted(Path("JarvisWatch").glob("*.swift"))
widget_swift = sorted(Path("JarvisWatchWidgets").glob("*.swift"))

shared_refs = [file_ref(p, "sourcecode.swift") for p in shared_swift]
app_swift_refs = [file_ref(p, "sourcecode.swift") for p in app_swift]
widget_swift_refs = [file_ref(p, "sourcecode.swift") for p in widget_swift]

# Shared files needed by WidgetKit extension (models + todo sync)
widget_shared_names = {"WatchSyncModels.swift", "WatchTodoSyncStore.swift"}
widget_shared_refs = [
    file_ref(p, "sourcecode.swift") for p in shared_swift if p.name in widget_shared_names
]

# Non-compiled support files in navigator
app_plist_ref = file_ref(Path("JarvisWatch/Info.plist"), "text.plist.xml")
app_ent_ref = file_ref(Path("JarvisWatch/JarvisWatch.entitlements"), "text.plist.entitlements")
widget_plist_ref = file_ref(Path("JarvisWatchWidgets/Info.plist"), "text.plist.xml")
widget_ent_ref = file_ref(Path("JarvisWatchWidgets/JarvisWatchWidgets.entitlements"), "text.plist.entitlements")

assets_path = Path("JarvisWatch/Assets.xcassets")
assets_ref = file_ref(assets_path, "folder.assetcatalog") if assets_path.exists() else None

# Optional Signing.local.xcconfig
local_xcconfig = Path("Signing.local.xcconfig")
local_xcconfig_ref = file_ref(local_xcconfig, "text.xcconfig") if local_xcconfig.is_file() else None

# Product references
app_product = obj(
    "product:JarvisWatch.app",
    "PBXFileReference",
    explicitFileType="wrapper.application",
    includeInIndex=0,
    path=f"{APP_NAME}.app",
    sourceTree="BUILT_PRODUCTS_DIR",
)
widget_product = obj(
    "product:JarvisWatchWidgets.appex",
    "PBXFileReference",
    explicitFileType="wrapper.app-extension",
    includeInIndex=0,
    path=f"{WIDGET_NAME}.appex",
    sourceTree="BUILT_PRODUCTS_DIR",
)

# Build phases: Widget Extension
widget_sources_phase = build_files(
    "widget-sources", "PBXSourcesBuildPhase", widget_shared_refs + widget_swift_refs
)
widget_frameworks_phase = build_files("widget-frameworks", "PBXFrameworksBuildPhase", [])
widget_resources_phase = build_files("widget-resources", "PBXResourcesBuildPhase", [])

# Build phases: Watch App
app_sources_phase = build_files(
    "app-sources", "PBXSourcesBuildPhase", shared_refs + app_swift_refs
)
app_frameworks_phase = build_files("app-frameworks", "PBXFrameworksBuildPhase", [])
app_resources_phase = build_files(
    "app-resources", "PBXResourcesBuildPhase", [assets_ref] if assets_ref else []
)
embed_widget_bf = obj(
    "bf:embed-widget",
    "PBXBuildFile",
    fileRef=widget_product,
    settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]},
)
embed_extensions_phase = obj(
    "phase:embed-extensions",
    "PBXCopyFilesBuildPhase",
    buildActionMask=2147483647,
    dstPath="",
    dstSubfolderSpec=13,  # PlugIns
    files=[embed_widget_bf],
    name="Embed Foundation Extensions",
    runOnlyForDeploymentPostprocessing=0,
)

# Build configurations
project_configs = []
app_configs = []
widget_configs = []

for mode in ("Debug", "Release"):
    base_proj = dict(
        SDKROOT="watchos",
        SUPPORTED_PLATFORMS="watchos watchsimulator",
        WATCHOS_DEPLOYMENT_TARGET=WATCHOS_MIN,
        SWIFT_VERSION="5.0",
        ALWAYS_SEARCH_USER_PATHS="NO",
        CLANG_ENABLE_MODULES="YES",
        ENABLE_USER_SCRIPT_SANDBOXING="YES",
        GCC_GENERATE_DEBUGGING_SYMBOLS="YES" if mode == "Debug" else "NO",
        SWIFT_OPTIMIZATION_LEVEL="-Onone" if mode == "Debug" else "-O",
        SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG" if mode == "Debug" else "",
        ONLY_ACTIVE_ARCH="YES" if mode == "Debug" else "NO",
        MARKETING_VERSION=MARKETING_VERSION,
        CURRENT_PROJECT_VERSION=BUILD_VERSION,
        JARVIS_ICLOUD_CONTAINER=ICLOUD_CONTAINER,
    )
    proj_cfg_props = {"buildSettings": base_proj, "name": mode}
    if local_xcconfig_ref:
        proj_cfg_props["baseConfigurationReference"] = local_xcconfig_ref
    project_configs.append(obj(f"projcfg:{mode}", "XCBuildConfiguration", **proj_cfg_props))

    signing = (
        dict(CODE_SIGN_STYLE="Automatic", DEVELOPMENT_TEAM=TEAM_ID)
        if TEAM_ID
        else dict(CODE_SIGN_STYLE="Automatic")
    )

    app_settings = dict(
        PRODUCT_NAME=APP_NAME,
        PRODUCT_MODULE_NAME="JarvisWatch",
        PRODUCT_BUNDLE_IDENTIFIER=APP_BUNDLE_ID,
        INFOPLIST_FILE="JarvisWatch/Info.plist",
        GENERATE_INFOPLIST_FILE="NO",
        CODE_SIGN_ENTITLEMENTS="JarvisWatch/JarvisWatch.entitlements",
        TARGETED_DEVICE_FAMILY="4",
        SKIP_INSTALL="NO",
        ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
        ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME="AccentColor",
        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"],
        SWIFT_EMIT_LOC_STRINGS="YES",
        **signing,
    )
    app_configs.append(obj(f"appcfg:{mode}", "XCBuildConfiguration", buildSettings=app_settings, name=mode))

    widget_settings = dict(
        PRODUCT_NAME=WIDGET_NAME,
        PRODUCT_MODULE_NAME="JarvisWatchWidgets",
        PRODUCT_BUNDLE_IDENTIFIER=WIDGET_BUNDLE_ID,
        INFOPLIST_FILE="JarvisWatchWidgets/Info.plist",
        GENERATE_INFOPLIST_FILE="NO",
        CODE_SIGN_ENTITLEMENTS="JarvisWatchWidgets/JarvisWatchWidgets.entitlements",
        TARGETED_DEVICE_FAMILY="4",
        SKIP_INSTALL="YES",
        APPLICATION_EXTENSION_API_ONLY="YES",
        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"],
        SWIFT_EMIT_LOC_STRINGS="YES",
        **signing,
    )
    widget_configs.append(
        obj(f"widgetcfg:{mode}", "XCBuildConfiguration", buildSettings=widget_settings, name=mode)
    )

# Targets & dependency
widget_target = obj(
    "target:JarvisWatchWidgets",
    "PBXNativeTarget",
    name="JarvisWatchWidgets",
    productName=WIDGET_NAME,
    productType="com.apple.product-type.app-extension",
    buildConfigurationList=config_list("JarvisWatchWidgets", widget_configs),
    productReference=widget_product,
    buildPhases=[widget_sources_phase, widget_frameworks_phase, widget_resources_phase],
    dependencies=[],
    buildRules=[],
)

project_id = ident("project:JarvisWatch")
widget_proxy = obj(
    "proxy:JarvisWatchWidgets",
    "PBXContainerItemProxy",
    containerPortal=project_id,
    proxyType=1,
    remoteGlobalIDString=widget_target,
    remoteInfo="JarvisWatchWidgets",
)
widget_dep = obj(
    "dep:JarvisWatchWidgets",
    "PBXTargetDependency",
    target=widget_target,
    targetProxy=widget_proxy,
)

app_target = obj(
    "target:JarvisWatch",
    "PBXNativeTarget",
    name="JarvisWatch",
    productName=APP_NAME,
    productType="com.apple.product-type.application",
    buildConfigurationList=config_list("JarvisWatch", app_configs),
    productReference=app_product,
    buildPhases=[
        app_sources_phase,
        app_frameworks_phase,
        app_resources_phase,
        embed_extensions_phase,
    ],
    dependencies=[widget_dep],
    buildRules=[],
)

# Groups
shared_group = group("SharedCore", shared_refs)
app_group_children = app_swift_refs + [app_plist_ref, app_ent_ref] + ([assets_ref] if assets_ref else [])
app_group = group("JarvisWatch", app_group_children)
widget_group = group("JarvisWatchWidgets", widget_swift_refs + [widget_plist_ref, widget_ent_ref])
products_group = group("Products", [app_product, widget_product])
main_children = [shared_group, app_group, widget_group, products_group]
if local_xcconfig_ref:
    main_children.insert(0, local_xcconfig_ref)
main_group = group("Project", main_children)

objects[project_id] = {
    "isa": "PBXProject",
    "attributes": {
        "BuildIndependentTargetsInParallel": 1,
        "LastSwiftUpdateCheck": "2730",
        "LastUpgradeCheck": "2730",
        "TargetAttributes": {
            app_target: {"CreatedOnToolsVersion": "27.3"},
            widget_target: {"CreatedOnToolsVersion": "27.3"},
        },
    },
    "compatibilityVersion": "Xcode 14.0",
    "developmentRegion": "zh-Hans",
    "knownRegions": ["zh-Hans", "en", "Base"],
    "mainGroup": main_group,
    "productRefGroup": products_group,
    "targets": [app_target, widget_target],
    "buildConfigurationList": config_list("Project", project_configs),
}


def encode(o):
    if isinstance(o, dict):
        return "{\n" + "\n".join(f"{k} = {encode(v)};" for k, v in o.items()) + "\n}"
    if isinstance(o, list):
        return "(" + ", ".join(map(encode, o)) + ")"
    if isinstance(o, int):
        return str(o)
    return json.dumps(o)


(TARGET / "project.pbxproj").write_text(
    "// !$*UTF8*$!\n"
    + encode(
        dict(
            archiveVersion=1,
            objectVersion=56,
            classes={},
            objects=objects,
            rootObject=project_id,
        )
    )
    + "\n",
    encoding="utf-8",
)

# Write shared Xcode scheme so CLI xcodebuild & Xcode IDE work cleanly immediately
scheme_dir = TARGET / "xcshareddata/xcschemes"
scheme_dir.mkdir(parents=True, exist_ok=True)
scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "2730"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{app_target}"
               BuildableName = "{APP_NAME}.app"
               BlueprintName = "JarvisWatch"
               ReferencedContainer = "container:JarvisWatch.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{app_target}"
            BuildableName = "{APP_NAME}.app"
            BlueprintName = "JarvisWatch"
            ReferencedContainer = "container:JarvisWatch.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
(scheme_dir / "JarvisWatch.xcscheme").write_text(scheme_xml, encoding="utf-8")
print(f"Generated {TARGET} (bundle={APP_BUNDLE_ID}, container={ICLOUD_CONTAINER}, team={TEAM_ID or 'unset'})")
