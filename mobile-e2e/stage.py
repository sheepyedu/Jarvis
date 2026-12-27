"""Stage the real Mac types, leaving out only the interactive application entry point."""
import hashlib, json, pathlib, re
here = pathlib.Path(__file__).resolve().parent
root = here.parent
dest = here / 'NativeSources'
dest.mkdir(exist_ok=True)
src = root / 'macOS/Jarvis'
files = {p.name:p for p in src.glob('*.swift')}
assert 'MobileCrypto.swift' in files and 'MobileGateway.swift' in files
for old in dest.glob('*.swift'):
    if old.name not in files:
        old.unlink()
for name, path in files.items():
    data = path.read_bytes()
    if name == 'JarvisApp.swift':
        data, count = re.subn(br'^@main struct JarvisDesktop.*?^\}', b'', data, flags=re.M|re.S)
        assert count == 1
    out = dest / name
    if not out.exists() or out.read_bytes() != data:
        out.write_bytes(data)
manifest = {}
for path in [*src.glob('Mobile*.swift'), *root.glob('relay/server/*.mjs'),
             *root.glob('ios/Packages/JarvisMobileCore/Sources/JarvisMobileCore/*.swift'),
             root/'ios/Packages/JarvisMobileCore/TestVectors.json', root/'docs/MOBILE_CONTRACT.md']:
    data = path.read_bytes()
    if path.parent == src:
        assert data == (dest / path.name).read_bytes()
    manifest[str(path.relative_to(root))] = hashlib.sha256(data).hexdigest()
(root/'output/mobile-e2e/inputs.json').write_text(json.dumps(manifest, indent=2, sort_keys=True)+'\n')
