#!/usr/bin/env python3
"""Generate a deterministic, offline Xcode project. No package resolution step."""
import hashlib
import json
import os
from pathlib import Path

os.chdir(Path(__file__).resolve().parents[1])
project = Path("OddotMobile.xcodeproj")
project.mkdir(exist_ok=True)
objects = {}


def ident(label):
    return hashlib.sha1(label.encode()).hexdigest()[:24].upper()


def obj(label, isa, **values):
    key = ident(label)
    assert key not in objects, label
    objects[key] = dict(isa=isa, **values)
    return key


def group(name, refs):
    return obj("group " + name, "PBXGroup", name=name, children=refs, sourceTree="<group>")


def configs(name, settings):
    rows = []
    for mode in ("Debug", "Release"):
        options = settings.copy()
        if name == "Project":
            debug = mode == "Debug"
            options.update(SWIFT_OPTIMIZATION_LEVEL="-Onone" if debug else "-O",
                           SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG" if debug else "",
                           APS_ENVIRONMENT="development" if debug else "production",
                           ONLY_ACTIVE_ARCH="YES" if debug else "NO",
                           DEBUG_INFORMATION_FORMAT="dwarf" if debug else "dwarf-with-dsym")
        rows.append(obj(name + mode, "XCBuildConfiguration", name=mode, buildSettings=options))
    return obj("configs " + name, "XCConfigurationList", buildConfigurations=rows,
               defaultConfigurationIsVisible=0, defaultConfigurationName="Release")


def phase(label, kind, files, **extra):
    return obj(label + kind, "PBX" + kind + "BuildPhase", files=files,
               buildActionMask=2147483647, runOnlyForDeploymentPostprocessing=0, **extra)


def build(label, ref, **extra):
    return obj("build " + label, "PBXBuildFile", fileRef=ref, **extra)


core, service, main = "OddotMobileCore", "OddotNotificationService", "OddotMobile"
common = dict(SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="18.0", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
              TARGETED_DEVICE_FAMILY="1", SUPPORTS_MACCATALYST="NO", SWIFT_VERSION="5.0",
              CLANG_ENABLE_MODULES="YES", ALWAYS_SEARCH_USER_PATHS="NO",
              MARKETING_VERSION="1.03", CURRENT_PROJECT_VERSION="73", CODE_SIGN_STYLE="Automatic",
              # Unsigned simulator apps cannot save the device identity in Keychain.
              **{"CODE_SIGNING_ALLOWED[sdk=iphonesimulator*]": "YES", "CODE_SIGN_IDENTITY[sdk=iphonesimulator*]": "-"})
groups, products, targets = [], {}, {}
for name, product, kind, filetype in [
    (core, "libOddotMobileCore.a", "library.static", "archive.ar"),
    (service, service + ".appex", "app-extension", "wrapper.app-extension"),
    (main, main + ".app", "application", "wrapper.application"),
]:
    folder = Path("Packages/OddotMobileCore/Sources/OddotMobileCore" if name == core else name)
    refs, sources, resources, links, deps = [], [], [], [], []
    options = dict(PRODUCT_NAME=name)
    for path in sorted(folder.rglob("*")):
        types = {".swift": "sourcecode.swift", ".plist": "text.plist.xml",
                 ".entitlements": "text.plist.entitlements", ".xcassets": "folder.assetcatalog"}
        if path.suffix not in types:
            continue
        ref = obj(str(path), "PBXFileReference", path=str(path), sourceTree="<group>",
                  lastKnownFileType=types[path.suffix])
        refs.append(ref)
        if path.suffix == ".swift":
            sources.append(build(str(path), ref))
        if path.suffix == ".xcassets":
            resources.append(build(str(path), ref))
    if name != core:
        strings = []
        for locale in ("en", "zh-Hans"):
            path = folder / f"{locale}.lproj/InfoPlist.strings"
            assert path.is_file(), path
            strings.append(obj(str(path), "PBXFileReference", path=str(path), name=locale,
                               sourceTree="<group>", lastKnownFileType="text.plist.strings"))
        localized = obj(name + " prompts", "PBXVariantGroup", name="InfoPlist.strings",
                        sourceTree="<group>", children=strings)
        refs.append(localized)
        resources.append(build(name + " prompts", localized))
    assert sources, name
    groups.append(group(name, refs))
    products[name] = obj(name + " product", "PBXFileReference", sourceTree="BUILT_PRODUCTS_DIR",
                         path=product, explicitFileType=filetype)
    if name != main:
        options.update(SKIP_INSTALL="YES", APPLICATION_EXTENSION_API_ONLY="YES")
    if name == core:
        options.update(DEFINES_MODULE="YES", SWIFT_VERSION="6.0", PRODUCT_MODULE_NAME=core)
    else:
        options.update(PRODUCT_BUNDLE_IDENTIFIER="local.oddot.mobile" + (".notification-service" if name == service else ""),
                       INFOPLIST_FILE=name + "/Info.plist", GENERATE_INFOPLIST_FILE="NO",
                       CODE_SIGN_ENTITLEMENTS=name + "/" + name + ".entitlements")
        links.append(build(name + " lib", products[core]))
        for dep in ([core, service] if name == main else [core]):
            proxy = obj(name + " proxy " + dep, "PBXContainerItemProxy", containerPortal=ident("root"),
                        proxyType=1, remoteGlobalIDString=targets[dep], remoteInfo=dep)
            deps.append(obj(name + " requires " + dep, "PBXTargetDependency", target=targets[dep], targetProxy=proxy))
    phases = [phase(name, "Sources", sources), phase(name, "Frameworks", links)]
    if name != core:
        phases.append(phase(name, "Resources", resources))
    if name == main:
        options.update(ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon")
        embed = build("embed", products[service], settings=dict(ATTRIBUTES=["RemoveHeadersOnCopy"]))
        phases.append(phase("embed", "CopyFiles", [embed], name="Embed App Extensions",
                            dstPath="", dstSubfolderSpec=13))
    targets[name] = obj(name, "PBXNativeTarget", name=name, productName=name, productReference=products[name],
                        productType="com.apple.product-type." + kind, buildConfigurationList=configs(name, options),
                        buildRules=[], dependencies=deps, buildPhases=phases)
product_group = group("Products", list(products.values()))
root = obj("root", "PBXProject", compatibilityVersion="Xcode 14.0", developmentRegion="zh-Hans",
           knownRegions=["zh-Hans", "en", "Base"], mainGroup=group("Project", groups + [product_group]),
           productRefGroup=product_group, targets=list(reversed(targets.values())),
           buildConfigurationList=configs("Project", common), attributes={"BuildIndependentTargetsInParallel": "YES"})


def encode(value):
    if isinstance(value, dict):
        return "{\n" + "\n".join(json.dumps(k) + " = " + encode(v) + ";" for k, v in value.items()) + "\n}"
    if isinstance(value, list):
        return "(" + ", ".join(map(encode, value)) + ")"
    return json.dumps(value)


def write(path, content):
    if not path.exists() or path.read_text() != content:
        path.write_text(content)


write(project / "project.pbxproj", "// !$*UTF8*$!\n" + encode(dict(
    archiveVersion=1, objectVersion=56, classes={}, objects=objects, rootObject=root)) + "\n")
schemes = project / "xcshareddata/xcschemes"
schemes.mkdir(parents=True, exist_ok=True)
app = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{targets[main]}" BuildableName="{main}.app" BlueprintName="{main}" ReferencedContainer="container:{project}"/>'
write(schemes / (main + ".xcscheme"), f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{app}</BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug"/>
  <LaunchAction buildConfiguration="Debug" launchStyle="0" useCustomWorkingDirectory="NO"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></LaunchAction>
  <ProfileAction buildConfiguration="Release"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
""")
