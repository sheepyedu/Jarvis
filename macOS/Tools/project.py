"""Regenerate the native Xcode project from Swift files and bundled resources."""
from pathlib import Path
import hashlib
import json
import os

root=Path(__file__).resolve().parents[1]
target=root/'Oddot.xcodeproj'
target.mkdir(exist_ok=True)
os.chdir(root)
objects={}
def ident(name):
    return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def obj(label,isa,**props):
    key=ident(label)
    objects[key]={"isa":isa,**props}
    return key
def group(name,refs):
    return obj(name,'PBXGroup',name=name,children=refs,sourceTree='<group>')
def files(folder,content,phase):
    refs=[]
    build=[]
    for path,kind in content:
        key=str(path)
        ref=obj(key,'PBXFileReference',lastKnownFileType=kind,path=key,sourceTree='<group>')
        refs.append(ref)
        build.append(obj(key+' ref','PBXBuildFile',fileRef=ref))
    return group(folder,refs),obj(phase,phase,buildActionMask=2147483647,files=build,runOnlyForDeploymentPostprocessing=0)
sources,compilePhase=files('Oddot',[(p,'sourcecode.swift') for p in sorted(Path('Oddot').glob('*.swift'))],'PBXSourcesBuildPhase')
# OddotRelay is copied as a folder. Reject extra files (including hidden credentials)
# before Xcode stages the SSH installer, and require its complete runtime.
relay = Path('Resources/OddotRelay')
installer = {
    'deploy-ssh.sh', 'install-linux.sh', 'Dockerfile', 'docker-compose.yml', 'Caddyfile',
    '.dockerignore', 'oddot-relay.service', 'oddot-relay-https.service',
    'apns.mjs', 'apple.mjs', 'memory.mjs', 'protocol.mjs', 'push.mjs', 'routing.mjs',
    'server.mjs', 'websocket.mjs',
}
if (relay.is_symlink() or not relay.is_dir() or {p.name for p in relay.iterdir()} != installer
        or any(p.is_symlink() or not p.is_file() for p in relay.iterdir())):
    raise SystemExit('Unexpected or missing files in Resources/OddotRelay')
upstream = Path('../relay/server')
if upstream.is_dir():
    stale = [name for name in sorted(installer) if not (upstream / name).is_file()
             or (upstream / name).is_symlink()
             or (upstream / name).read_bytes() != (relay / name).read_bytes()]
    if stale:
        raise SystemExit('Bundled relay differs from relay/server: ' + ', '.join(stale))
resources,bundlePhase=files('Resources',[(p,'folder' if p.is_dir() else 'image.icns' if p.suffix == '.icns' else 'text') for p in sorted(Path('Resources').iterdir()) if not p.name.startswith('.') and p.name != 'OddotID']+[(Path('../connectors/oddot_connectors/wechat_local.py'),'text.script.python'), (Path('.build/Connector'),'folder')],'PBXResourcesBuildPhase')
# Local Python tools can leave builder paths in OddotID/__pycache__. Copy just the scripts.
identity,identityPhase=files('OddotID',[(p,'text.script.python') for p in sorted(Path('Resources/OddotID').glob('*.py'))],'PBXCopyFilesBuildPhase')
objects[identityPhase].update(dstPath='OddotID',dstSubfolderSpec=7)
objects[resources]['children'].append(identity)
if os.environ.get('ODDOT_ZSTD_LIBRARY'):
    zstd = Path(os.environ['ODDOT_ZSTD_LIBRARY']).resolve(strict=True)
    if not zstd.is_file() or zstd.name != 'libzstd.a':
        raise SystemExit("Expected ODDOT_ZSTD_LIBRARY to point to libzstd.a")
else:
    zstd = next((p for p in [Path('/opt/homebrew/opt/zstd/lib/libzstd.a'), Path('/usr/local/opt/zstd/lib/libzstd.a')] if p.is_file()),None)
if zstd is None:
    raise SystemExit("Install the zstd static library (brew install zstd) before building Oddot.")
configs=[]
targets=[]
for mode in ['Debug','Release']:
    configs.append(obj(mode,'XCBuildConfiguration',buildSettings=dict(SDKROOT='macosx',GCC_GENERATE_DEBUGGING_SYMBOLS='YES' if mode=='Debug' else 'NO',SWIFT_SERIALIZE_DEBUGGING_OPTIONS='NO',SUPPORTED_PLATFORMS='macosx',MACOSX_DEPLOYMENT_TARGET='26.0',SWIFT_VERSION='5.0',ALWAYS_SEARCH_USER_PATHS='NO',CLANG_ENABLE_MODULES='YES',SWIFT_OPTIMIZATION_LEVEL='-Onone' if mode=='Debug' else '-O',SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG' if mode=='Debug' else '',ONLY_ACTIVE_ARCH='YES' if mode=='Debug' else 'NO'),name=mode))
    targets.append(obj('Oddot '+mode,'XCBuildConfiguration',buildSettings=dict(PRODUCT_NAME='Oddot',PRODUCT_BUNDLE_IDENTIFIER='local.oddot.desktop',INFOPLIST_FILE='Info.plist',GENERATE_INFOPLIST_FILE='YES',INFOPLIST_KEY_CFBundleIconFile='Oddot.icns',INFOPLIST_KEY_CFBundleDisplayName='Oddot',INFOPLIST_KEY_LSApplicationCategoryType='public.app-category.productivity',INFOPLIST_KEY_NSHumanReadableCopyright='Oddot',CODE_SIGN_IDENTITY='-',CODE_SIGN_ENTITLEMENTS='Oddot.entitlements',CODE_SIGN_INJECT_BASE_ENTITLEMENTS='NO',ENABLE_HARDENED_RUNTIME='YES',MARKETING_VERSION='1.03',CURRENT_PROJECT_VERSION='74',OTHER_LDFLAGS=[str(zstd),'-Wl,-needed_framework,AVKit'],SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) ODDOT_ZSTD',ENABLE_APP_SANDBOX='NO'),name=mode))
    if mode == 'Debug':
        # Keep native AVKit linked to the executable inspected by build.sh.
        objects[targets[-1]]['buildSettings']['ENABLE_DEBUG_DYLIB'] = 'NO'
def config(name,rows):
    return obj('config '+name,'XCConfigurationList',buildConfigurations=rows,defaultConfigurationIsVisible=0,defaultConfigurationName="Release")
product=obj('app','PBXFileReference',explicitFileType='wrapper.application',path='Oddot.app',sourceTree='BUILT_PRODUCTS_DIR')
productGroup=group("Products",[product])
app=obj('OddotApp','PBXNativeTarget',name='Oddot',productName='Oddot',productType='com.apple.product-type.application',buildConfigurationList=config('Oddot',targets),productReference=product,buildPhases=[compilePhase,bundlePhase,identityPhase],dependencies=[],buildRules=[])
project=obj('project','PBXProject',compatibilityVersion='Xcode 14.0',developmentRegion='zh-Hans',knownRegions=['zh-Hans','en','Base'],mainGroup=group('Project',[sources,resources,productGroup]),productRefGroup=productGroup,targets=[app],buildConfigurationList=config('Project',configs))
def encode(o):
    if isinstance(o,dict):
        return '{\n'+'\n'.join(k+' = '+encode(v)+';' for k,v in o.items())+'\n}'
    if isinstance(o,list):
        return '('+', '.join(map(encode,o))+')'
    return json.dumps(o)
(target/'project.pbxproj').write_text("// !$*UTF8*$!\n"+encode(dict(archiveVersion=1,objectVersion=56,classes={},objects=objects,rootObject=project))+"\n")
