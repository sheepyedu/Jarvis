"""Build a separate single-simulator host from an isolated copy of the actual iOS sources."""
import os, pathlib, plistlib, shutil, subprocess, sys
P = pathlib.Path
tools = P(__file__).resolve().parent
ios = tools.parents[1]
dest = P(sys.argv[1]).resolve()
dest.mkdir(parents=True, exist_ok=True)
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
for name in ("JarvisMobile", "JarvisNotificationService", "Packages/JarvisMobileCore/Sources"):
    shutil.copytree(ios/name, dest/name, ignore=shutil.ignore_patterns("JarvisMobileApp.swift"))
shutil.copyfile(ios.parent/"macOS/Jarvis/MemoryArtwork.swift", dest/"JarvisMobile/MemoryArtwork.swift")
shutil.copyfile(tools/"Host.swift", dest/"JarvisMobile/MatrixHost.swift")
# Set the private sheet selection only inside these test copies. The actual sheet,
# its editor, all modifiers, and the system controls remain the original SwiftUI code.
for view, target, setup in [
    ("MobileMemoryView", ".sheet(item: $edit)", """
            if app.route == "memory-search" { query = "MemoraX Work" }
            if app.route == "memory-projects" { selection = .projects }
            if app.route == "editor-memory" { edit = app.data.memories.first }
            if app.route == "editor-new-memory" { creating = true }
        """),
    ("MobileTodoView", ".sheet(item: $editing)", """
            if app.route == "editor-todo" { editing = app.data.todos.first }
        """)
]:
    source=dest/"JarvisMobile"/(view+".swift")
    text=source.read_text()
    assert text.count(target)==1
    source.write_text(text.replace(target,".onAppear {"+setup+"}\n        "+target))
(dest/"Tools").mkdir()
generator = (ios/"Tools/project.py").read_text().replace('"local.jarvis.mobile"', '"local.jarvis.mobile.matrix72"')
(dest/"Tools/project.py").write_text(generator)
plist = dest/"JarvisMobile/Info.plist"
info = plistlib.loads(plist.read_bytes())
info.pop("CFBundleURLTypes", None)
info["CFBundleDisplayName"] = "MemoraX Work Matrix"
plist.write_bytes(plistlib.dumps(info))
subprocess.run([sys.executable,"Tools/project.py"], cwd=dest,check=True)
subprocess.run(["xcodebuild","-quiet","-project","JarvisMobile.xcodeproj","-scheme","JarvisMobile",
                "-sdk","iphonesimulator","-configuration","Debug","-destination","generic/platform=iOS Simulator",
                "-derivedDataPath",str(dest/"derived"),"ARCHS=arm64","build"], cwd=dest, check=True)
print("Built independent simulator-only matrix host")
