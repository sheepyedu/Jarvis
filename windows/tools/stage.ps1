# Assemble a new Windows x64 portable directory using the offline build cache.
param([Parameter(Mandatory)][string]$BuildRoot,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$Payload)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $BuildRoot
function Expand-Checked([string]$Archive,[string]$Destination) {
    & tar.exe -xf $Archive -C $Destination
    if ($LASTEXITCODE -ne 0) { throw "Could not expand $Archive" }
}
if($Name -notmatch '^[a-zA-Z0-9_.-]+$' -or (Test-Path -LiteralPath $Name)){throw 'A new staging directory is required'}
$Target = New-Item -ItemType Directory -Path $Name
$Electronic = "tools\electron-v45.8.2-win32-x64.zip"
if((Get-FileHash -Algorithm SHA256 $Electronic).Hash -ne '995589212D0DACEB6E37E828DCC565765C343ABA9BF2B7ACBC4F912C8B1BE3B3'){throw 'Unexpected Electron runtime'}
Expand-Checked $Electronic $Target.FullName
Expand-Checked $Payload $Target.FullName
$Runtime = New-Item -ItemType Directory -Path "$Name\resources\runtime"
Expand-Checked tools\py.tar.gz "$Name\resources"
Expand-Checked tools\rtc.tar.gz "$Runtime\Lib\site-packages"
$Video=New-Item -ItemType Directory -Path "temp\$Name-media"
Expand-Checked tools\ffmpeg.tar.gz $Video.FullName
$Exe=Get-ChildItem -LiteralPath "$Video\imageio_ffmpeg\binaries" -Filter '*.exe'
if(@($Exe).Count -ne 1){throw 'Missing FFmpeg binary'}
Copy-Item -LiteralPath $Exe.FullName -Destination "$Name\resources\ffmpeg.exe"
Copy-Item -Path "$Video\imageio_ffmpeg-*.dist-info\licenses\LICENSE" -Destination "$Name\resources\imageio-ffmpeg-license.txt"
Expand-Checked tools\brand.tar.gz tools
$env:ELECTRON_RUN_AS_NODE='1'
$env:TEMP="$pwd\temp"
$env:TMP=$env:TEMP
& "$Name\electron.exe" tools\tools\brand.mjs $Target.FullName | Out-Host
if(!(Test-Path "$Name\Jarvis.exe")){throw 'Branding failed'}
Move-Item "$Name\electron.exe" "temp\$Name-electron.exe"
Move-Item "$Name\resources\default_app.asar" "temp\$Name-default_app.asar"
& "$Name\Jarvis.exe" -p 'process.versions.node' | Out-Host
& "$Name\resources\runtime\python.exe" -IB -c 'import aiortc, av, ssl, requests, openpyxl, sqlite3, tzdata'
if ($LASTEXITCODE -ne 0) { throw 'Runtime check failed' }
(Get-Item "$Name\Jarvis.exe").VersionInfo | Select-Object FileDescription,ProductName,ProductVersion
Get-ChildItem -Path $Name -Recurse -File | Measure-Object -Property Length -Sum | Select-Object Count,Sum
