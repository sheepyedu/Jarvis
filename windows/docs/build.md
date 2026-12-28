# Windows x64 便携版构建

可以在 macOS 或 Windows 准备资源和离线缓存。最后一步在 Windows x64 上运行，它会写入应用图标和版本信息，再启动随包的 Python 检查依赖。构建目录应独立于源码、应用配置和测试数据。

## 准备

- 从完整的 Jarvis 仓库开始。需要同一次提交的 `windows`、`connectors/jarvis_connectors` 和 `macOS/Resources`。以下命令从仓库根目录运行。
- 构建机使用 Node.js 22.12 或更高版本、npm、Python 3.10 或更高版本。在线准备 wheel 需要 pip。运行测试建议使用 Node.js 24。Windows 最终组装需 PowerShell 和 `tar.exe`。
- 使用干净检出，确认 `windows/assets/jarvis.png` 存在。不要复制本机配置、账号、聊天、测试目录或 SSH 文件。`npm run package` 会重建 `windows/artifacts/resources`。准备工具的 `--root` 必须在 `windows/` 之外。
- `npm ci --ignore-scripts` 按锁文件安装构建依赖，跳过 Electron 的安装时下载。Windows 的 Electron 分发包单独校验。保留 npm 可选依赖，图标和 Vite 会用到对应宿主平台的二进制模块。

## 1. 生成资源和缓存

下面两种方式任选其一。`npm run build` 会先执行 `tools/assets.mjs`，再进行类型检查和构建。`npm run package` 调用 `tools/package.cjs`，只收集应用资源、运行依赖及限定的服务文件。

### macOS

```sh
set -e
build_root="$HOME/JarvisWinBuild"
(
  cd windows
  npm ci --ignore-scripts
  npm run build
  npm run package
)
python3 windows/tools/cache-win.py --root "$build_root" --payload
python3 windows/tools/cache-win.py --root "$build_root" --check --payload
```

### Windows PowerShell

```powershell
$ErrorActionPreference = 'Stop'
$BuildRoot = 'D:\JarvisWinBuild'
Push-Location .\windows
try {
    & npm.cmd ci --ignore-scripts
    if ($LASTEXITCODE) { throw 'npm ci failed' }
    & npm.cmd run build
    if ($LASTEXITCODE) { throw 'Build failed' }
    & npm.cmd run package
    if ($LASTEXITCODE) { throw 'Package failed' }
} finally {
    Pop-Location
}
& python.exe .\windows\tools\cache-win.py --root $BuildRoot --payload
if ($LASTEXITCODE) { throw 'Cache preparation failed' }
& python.exe .\windows\tools\cache-win.py --root $BuildRoot --check --payload
if ($LASTEXITCODE) { throw 'Cache verification failed' }
```

### 目录和版本

| 独立构建目录中的文件 | 用途 |
| --- | --- |
| `tools/electron-v45.8.2-win32-x64.zip` | 官方 Windows x64 Electron，准备和组装均检查内置 SHA-256 |
| `tools/py.tar.gz` | 根目录 `runtime/`，内含 CPython 3.12.10 embeddable amd64 和连接器所需模块 |
| `tools/rtc.tar.gz` | 直接展开到 `runtime/Lib/site-packages/`，含 aiortc 1.18.0、av 19.1.0 和依赖 |
| `tools/ffmpeg.tar.gz` | imageio-ffmpeg 0.8.2 的 Windows wheel 内容。组装时提取一个 FFmpeg 可执行文件和随附许可 |
| `tools/brand.tar.gz` | `tools/brand.mjs` 与锁定的 resedit、pe-library，供组装时修改图标和版本 |
| `tools/stage.ps1`、`tools/inputs.sha256`、`tools/SHA256SUMS` | 组装脚本、源码输入指纹和缓存完整性清单 |
| `payload.tar.gz`、`payload.tar.gz.sha256` | 本次应用资源，根目录为 `resources/app/` 和 `resources/service/` |
| `vendor/` | 重新构建缓存时复用的原始 ZIP 和 wheel，不放进产品目录 |

`tools/cache-win.py` 固定 31 个 Python 包的版本，包括传递依赖。它通过 `pip download` 选择 `cp312`、`win_amd64` 的兼容 wheel，不把 Windows 包安装到构建机环境。按相对路径校验三组解包内容，排除安装器生成的路径、启动脚本和记录文件。`python312._pth` 使用 `python312.zip`、`.`、`Lib/site-packages` 和 `import site`。`tools/windows-requirements.txt` 中的范围用于了解依赖，复现时以脚本的固定清单为准。

## 2. 跨机器传输与离线复用

如果在 Mac 生成，向 Windows 独立目录复制 `tools/SHA256SUMS` 及清单中列出的文件、`payload.tar.gz` 和 `payload.tar.gz.sha256`。用二进制方式传输并保留目录层次。仅组装时无需复制 `vendor/`、`node_modules/` 或源码。清单用于发现传输损坏，请从可信构建机取得清单和资源。

- 再次构建应用时，重跑 `npm run build` 和 `npm run package`，再执行 `python3 windows/tools/cache-win.py --root "$build_root" --offline --payload`。已有清单通过时，只更新应用资源。
- `--check --payload` 只核验缓存及应用资源。省略 `--payload` 时只处理缓存。`--offline` 阻止准备工具下载和调用 pip；npm 的离线依赖需另行准备。
- 脚本或锁文件改动后，用 `--refresh` 重新生成缓存。保留 `vendor/` 后可用 `--refresh --offline`。若指定的旧目录已有同名文件却缺少清单，先使用新目录。`--refresh` 会替换同名缓存。
- 使用镜像时，`--source` 接受本地目录或 HTTPS 基址，要求包含 `python-3.12.10-embed-amd64.zip` 和 `electron-v45.8.2-win32-x64.zip`。本地 Python ZIP 也可命名为 `python.zip`。`--index-url` 指定 HTTPS Python 简单索引。`--wheelhouse` 直接使用本地 wheel 目录，不调用 pip，每个固定版本只放一个兼容 wheel。
- 若出现 SHA 不一致、wheel 缺失或同版本存在多个包，核对镜像版本、架构和文件完整性后重建。保留校验逻辑。更新 Python 包、Electron 或 FFmpeg 需重新验证运行时、功能和分发许可。

完整本地镜像示例，路径按实际位置替换。

```sh
python3 windows/tools/cache-win.py --root "$build_root" \
  --source /Volumes/BuildMirror/zip --wheelhouse /Volumes/BuildMirror/wheels \
  --offline --refresh --payload
```

## 3. 在 Windows 组装

先检查传输完整性。每次选择新的 `$Name`，使用独立 PowerShell 进程运行 `stage.ps1`，避免它设置的 `ELECTRON_RUN_AS_NODE` 影响后续启动。

```powershell
$ErrorActionPreference = 'Stop'
$BuildRoot = 'D:\JarvisWinBuild'
$Name = 'Jarvis-win-x64-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
foreach ($Manifest in @('tools\SHA256SUMS', 'payload.tar.gz.sha256')) {
    $File = Join-Path $BuildRoot $Manifest
    foreach ($Line in Get-Content -LiteralPath $File) {
        if ($Line -notmatch '^([0-9a-f]{64})  ([A-Za-z0-9._-]+)$') { throw 'Invalid checksum line' }
        $Expected = $Matches[1]
        $Path = Join-Path (Split-Path $File -Parent) $Matches[2]
        if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $Expected) {
            throw "Checksum mismatch $Path"
        }
    }
}
New-Item -Path (Join-Path $BuildRoot 'temp') -ItemType Directory -Force | Out-Null
& powershell.exe -NoProfile -File (Join-Path $BuildRoot 'tools\stage.ps1') `
    -BuildRoot $BuildRoot -Name $Name -Payload (Join-Path $BuildRoot 'payload.tar.gz')
if ($LASTEXITCODE) { throw 'Windows staging failed' }
$App = Join-Path $BuildRoot $Name
Get-Item -LiteralPath (Join-Path $App 'Jarvis.exe') | Select-Object FullName, VersionInfo
```

组装成功时，输出应包含 Node 版本、应用版本信息和文件统计。脚本用内置 Python 检查 aiortc、av、SSL、requests、openpyxl、SQLite 和时区数据。保留整个 `$App` 目录及许可文件，应用依赖同级资源与动态库。`temp/`、`vendor/` 和 `tools/` 仅供构建使用。

仅完成缓存校验或运行时导入检查，仍需要在 Windows 上对成品运行脚本与图形界面回归。连接器专项步骤见 [连接器验收清单](connectors.md)。品牌写入只设置图标与版本，未执行 Authenticode 签名。

### Electron Fuses 加固

在打包 ZIP 或签名之前，应对组装生成的 `Jarvis.exe` 执行零依赖的 Electron Fuse v1 加固：禁用 `EnableNodeOptionsEnvironmentVariable` 与 `EnableNodeCliInspectArguments`（阻止 `NODE_OPTIONS` 和 `--inspect` 注入），同时保持 `RunAsNode` 启用以支持内置 MCP 服务和受控子进程脚本。

```powershell
& node.exe .\tools\harden-fuses.mjs --apply "$App\Jarvis.exe"
& node.exe .\tools\harden-fuses.mjs --inspect "$App\Jarvis.exe"
```

也可以在没有独立 Node.js 的 Windows 组装机上，用暂存的 `temp\$Name-electron.exe`（在 `ELECTRON_RUN_AS_NODE=1` 下）对 `$App\Jarvis.exe` 执行同样的 `--apply` 与 `--inspect` 命令（切勿用 `Jarvis.exe` 自身原地覆盖自身）。

### 校验并生成 ZIP

在独立构建根目录中，执行以下命令。请将脚本路径调整为源码中 tools 目录下的 portable-zip.py。脚本对应用目录单独归档，拒绝 QA 夹具（`agents-fixture.cjs`、`desktop-channel-fixture.cjs`）、非 x64 原生二进制（拦截 ARM64 `0xAA64`、Mach-O 与 ELF）、`third_party/conpty` / `deps/winpty` / 测试文件、包含开发依赖的 `notices.txt` 以及个人数据或链接，并回读完整 ZIP 和写出校验文件。需要 Python 3.11 或更高，随包 Python 可用。

```powershell
& "$App\resources\runtime\python.exe" -IB .\tools\portable-zip.py $BuildRoot --source $Name
Get-FileHash -Algorithm SHA256 "$BuildRoot\artifacts\Jarvis-Windows-x64-preview.zip"
```

分发前另行核对许可、签名和更新渠道。更新源码后务必重新组装空白目标，避免旧资源残留。
