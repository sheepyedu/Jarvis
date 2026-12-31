#!/usr/bin/env python3
"""Run the real application in an isolated XCTest project on Jarvis-AppChecks72."""
import json, os, pathlib, shutil, subprocess, sys, tempfile, runpy, datetime, hashlib
from pathlib import Path
from xml.etree import ElementTree as ET

HERE = Path(__file__).resolve().parent
IOS = HERE.parents[1]
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
DEVICE = "Jarvis-AppChecks72"
NAME = "JarvisMobileUITests"

def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()

def device():
    choices = [d for runtime, devices in json.loads(sim("list", "devices", "available", "-j"))["devices"].items()
               if "iOS-27-3" in runtime for d in devices if d["name"] == DEVICE]
    if len(choices) != 1:
        raise RuntimeError("Exactly one dedicated Jarvis-AppChecks72 simulator is required")
    return choices[0]

def stage(work):
    for name in ("JarvisMobile", "JarvisNotificationService", "Packages/JarvisMobileCore/Sources"):
        shutil.copytree(IOS / name, work / name)
    shutil.copy2(IOS.parent / "macOS/Jarvis/MemoryArtwork.swift", work / "JarvisMobile/MemoryArtwork.swift")
    (work / "Tools").mkdir()
    shutil.copy2(IOS / "Tools/project.py", work / "Tools/project.py")
    shutil.copy2(HERE / "NavigationUITests.swift", work / "NavigationUITests.swift")
    # Reuse the production generator unchanged in a temporary copy. Its helpers
    # construct an additional standard UI-testing bundle and TestAction there.
    context = runpy.run_path(str(work / "Tools/project.py"))
    obj, group, phase, build, configs, encode = (context[k] for k in ("obj", "group", "phase", "build", "configs", "encode"))
    project, objects = context["project"], context["objects"]
    app, root = context["targets"]["JarvisMobile"], context["root"]
    src = obj("ui-test-source", "PBXFileReference", path="NavigationUITests.swift", sourceTree="<group>", lastKnownFileType="sourcecode.swift")
    product = obj("ui-test-product", "PBXFileReference", path=NAME+".xctest", sourceTree="BUILT_PRODUCTS_DIR", explicitFileType="wrapper.cfbundle")
    proxy = obj("ui-proxy", "PBXContainerItemProxy", containerPortal=root, proxyType=1, remoteGlobalIDString=app, remoteInfo="JarvisMobile")
    dependency = obj("ui-dep", "PBXTargetDependency", target=app, targetProxy=proxy)
    options = dict(PRODUCT_NAME=NAME, PRODUCT_BUNDLE_IDENTIFIER="local.jarvis.mobile.navigationUITests",
                   TEST_TARGET_NAME="JarvisMobile", GENERATE_INFOPLIST_FILE="YES", SKIP_INSTALL="YES")
    target = obj(NAME, "PBXNativeTarget", name=NAME, productName=NAME, productReference=product,
                 productType="com.apple.product-type.bundle.ui-testing", buildConfigurationList=configs(NAME, options),
                 buildRules=[], dependencies=[dependency],
                 buildPhases=[phase(NAME,"Sources",[build("ui-test-swift",src)]), phase(NAME,"Frameworks",[]), phase(NAME,"Resources",[])])
    objects[root]["targets"].append(target)
    objects[root]["attributes"]["TargetAttributes"] = {target: {"TestTargetID":app}}
    objects[objects[root]["mainGroup"]]["children"].append(group(NAME,[src]))
    objects[objects[root]["productRefGroup"]]["children"].append(product)
    (project/"project.pbxproj").write_text("// !$*UTF8*$!\n"+encode(dict(
        archiveVersion=1, objectVersion=56, classes={}, objects=objects, rootObject=root))+"\n")
    scheme = ET.parse(project/"xcshareddata/xcschemes/JarvisMobile.xcscheme")
    entry = ET.SubElement(scheme.find("BuildAction/BuildActionEntries"),"BuildActionEntry",
        buildForTesting="YES",buildForRunning="NO",buildForProfiling="NO",buildForArchiving="NO",buildForAnalyzing="NO")
    ref = dict(BuildableIdentifier="primary",BlueprintIdentifier=target,BuildableName=NAME+".xctest",
        BlueprintName=NAME,ReferencedContainer="container:JarvisMobile.xcodeproj")
    ET.SubElement(entry,"BuildableReference",**ref)
    test_action = scheme.find("TestAction")
    test_action.set("shouldUseLaunchSchemeArgsEnv","NO")
    testable = ET.SubElement(ET.SubElement(test_action,"Testables"),"TestableReference", skipped="NO",parallelizable="NO")
    ET.SubElement(testable,"BuildableReference",**ref)
    scheme.write(project/"xcshareddata/xcschemes/NavigationUITests.xcscheme", encoding="utf-8", xml_declaration=True)
    return {str(p.relative_to(work)):hashlib.sha256(p.read_bytes()).hexdigest()
            for p in work.rglob("*") if p.is_file() and "xcodeproj" not in str(p)}

def main():
    d = device()
    if d["state"] != "Shutdown":
        raise RuntimeError("Dedicated simulator is already in use")
    uid = d["udid"]
    out = HERE/"results"/datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    out.mkdir(parents=True)
    print("Evidence",out,flush=True)
    bundle = out/"Navigation.xcresult"
    with tempfile.TemporaryDirectory(prefix="jarvis-navigation-") as directory:
        work = Path(directory)
        hashes = stage(work)
        (out/"sources.json").write_text(json.dumps(hashes,indent=2,sort_keys=True))
        cmd=["xcodebuild","test","-project","JarvisMobile.xcodeproj","-scheme","NavigationUITests",
             "-configuration","Debug","-destination","platform=iOS Simulator,id="+uid,
             "-derivedDataPath",str(work/"Derived"),"-resultBundlePath",str(bundle),
             "-parallel-testing-enabled","NO","-maximum-concurrent-test-simulator-destinations","1",
             "-jobs","3","-test-timeouts-enabled","YES","-default-test-execution-time-allowance","120"]
        try:
            with (out/"xcodebuild.log").open("w") as log:
                result=subprocess.run(cmd,cwd=work,stdout=log,stderr=subprocess.STDOUT)
        finally:
            if device()["state"] != "Shutdown":
                subprocess.run(["xcrun","simctl","shutdown",uid],check=True)
            (out/"device.json").write_text(json.dumps(device(),indent=2))
        if bundle.exists():
            for command in ["summary","tests"]:
                with (out/(command+".json")).open("w") as dest:
                    subprocess.run(["xcrun","xcresulttool","get","test-results",command,"--path",str(bundle)],stdout=dest)
            subprocess.run(["xcrun","xcresulttool","export","attachments","--path",str(bundle),"--output-path",str(out/"attachments")])
        print("xcodebuild exit", result.returncode,flush=True)
        return result.returncode

if __name__=="__main__":
    sys.exit(main())
