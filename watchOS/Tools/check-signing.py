#!/usr/bin/env python3
"""Exercise release configuration in isolation, without signing or launching a simulator."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def verify(folder, label, config, app, container, overrides=None):
    local = folder / 'Signing.local.xcconfig'
    local.write_text(config, encoding='utf-8')
    env = {k: v for k, v in os.environ.items() if not k.startswith('JARVIS_')}
    env.update(overrides or {})
    subprocess.run([sys.executable, 'Tools/project.py'], cwd=folder, env=env,
                   stdout=subprocess.DEVNULL, check=True)
    project = (folder / 'JarvisWatch.xcodeproj/project.pbxproj').read_text()
    for bundle in (app, app + '.widgets'):
        assert project.count(f'PRODUCT_BUNDLE_IDENTIFIER = "{bundle}";') == 2, (label, bundle)
    assert project.count(f'JARVIS_ICLOUD_CONTAINER = "{container}";') == 2
    assert project.count('DEVELOPMENT_TEAM = "ABCD987654";') == 4
    for target in ('JarvisWatch', 'JarvisWatchWidgets'):
        info = plistlib.loads((folder / target / 'Info.plist').read_bytes())
        entitlements = plistlib.loads((folder / target / (target + '.entitlements')).read_bytes())
        assert list(info['NSUbiquitousContainers']) == [container]
        assert info['CFBundleIdentifier'] == '$(PRODUCT_BUNDLE_IDENTIFIER)'
        assert entitlements['com.apple.developer.icloud-container-identifiers'] == [container]
        assert entitlements['com.apple.developer.ubiquity-container-identifiers'] == [container]
        assert entitlements['com.apple.developer.icloud-services'] == ['CloudDocuments']
    print('PASS', label, app, app + '.widgets', container)


def main():
    with tempfile.TemporaryDirectory(prefix='jarvis-watch-config-') as temp:
        folder = Path(temp)
        (folder / 'Tools').mkdir()
        shutil.copy2(ROOT / 'Tools/project.py', folder / 'Tools/')
        for path in ('JarvisWatch', 'JarvisWatchWidgets', 'SharedCore'):
            shutil.copytree(ROOT / path, folder / path)
        sample = (ROOT / 'Signing.xcconfig.example').read_text().replace('YOUR_TEAM_ID_HERE', 'ABCD987654')
        verify(folder, 'example-sdk', sample, 'com.yourname.jarvis.pulse', 'iCloud.com.yourname.jarvis.pulse')
        verify(folder, 'qualified', '''DEVELOPMENT_TEAM = ABCD987654
PRODUCT_BUNDLE_IDENTIFIER[sdk=watchos*] = org.example.solo  // watch only
PRODUCT_BUNDLE_IDENTIFIER[sdk=iphoneos*] = org.example.ignored
JARVIS_ICLOUD_CONTAINER = iCloud.org.example.shared
''', 'org.example.solo', 'iCloud.org.example.shared')
        verify(folder, 'plain-with-default-container', '''DEVELOPMENT_TEAM = ABCD987654
PRODUCT_BUNDLE_IDENTIFIER = "org.example.plain"
''', 'org.example.plain', 'iCloud.org.example.plain')
        verify(folder, 'override', sample, 'org.example.dev', 'iCloud.org.example.devshare', {
            'JARVIS_WATCH_BUNDLE_ID': 'org.example.dev',
            'JARVIS_ICLOUD_CONTAINER': 'iCloud.org.example.devshare'})
    for script in ('watch-screens.sh', 'watch-exchange.sh'):
        subprocess.run(['/bin/bash', '-n', str(ROOT / 'Tools' / script)], check=True)
        assert 'com.jarvis.pulse' not in (ROOT / 'Tools' / script).read_text()
    print('PASS simulator scripts resolve the built identifier without a fixed production ID')


if __name__ == '__main__':
    main()
