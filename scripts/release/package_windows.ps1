param([string]$CertificateThumbprint = $env:WINDOWS_CERTIFICATE_THUMBPRINT,
      [string]$SignTool = 'signtool', [string]$MakeNSIS = 'makensis',
      [switch]$TrustedSigning)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../..").Path
if ($TrustedSigning -and !$CertificateThumbprint) { throw 'Set WINDOWS_CERTIFICATE_THUMBPRINT to a code-signing certificate in your certificate store' }
if (!$env:UPDATE_SIGNING_KEY_FILE) { throw 'Set UPDATE_SIGNING_KEY_FILE to your external Ed25519 seed file' }
$config = Get-Content "$PSScriptRoot/config.json" -Raw | ConvertFrom-Json
& "$root/platforms/windows/build.ps1"
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
$build = "$root/platforms/windows/build/Release"
function Sign-Artifact([string]$Path) {
    & $SignTool sign /sha1 $CertificateThumbprint /fd SHA256 /tr 'http://timestamp.digicert.com' /td SHA256 $Path
    if ($LASTEXITCODE -ne 0) { throw 'Authenticode signing failed' }
    & $SignTool verify /pa $Path
    if ($LASTEXITCODE -ne 0) { throw 'Authenticode verification failed' }
}
if ($TrustedSigning) {
    Sign-Artifact "$build/ClipboardNotes.exe"
    Sign-Artifact "$build/WinSparkle.dll"
}
New-Item -ItemType Directory -Force "$root/dist" | Out-Null
$installer = "$root/dist/note-todo-$($config.version)-windows-x64-setup.exe"
& $MakeNSIS "/DBUILD_DIR=$build" "/DOUTPUT_FILE=$installer" "/DAPP_VERSION=$($config.version)" "$root/platforms/windows/installer.nsi"
if ($LASTEXITCODE -ne 0) { throw 'Installer build failed' }
& "$root/tests/release/windows_installer.ps1" -Installer $installer
if ($LASTEXITCODE -ne 0) { throw 'Installer regression checks failed' }
$prepareMode = '--community'
if ($TrustedSigning) {
    Sign-Artifact $installer
    $prepareMode = '--platform-signed'
}
python "$PSScriptRoot/prepare.py" --platform windows --artifact $installer $prepareMode
if ($LASTEXITCODE -ne 0) { throw 'Update signing failed' }

python "$PSScriptRoot/package_windows_portable.py" --build-dir $build
if ($LASTEXITCODE -ne 0) { throw 'Portable packaging failed' }
python "$PSScriptRoot/prepare.py" --platform windows --artifact "$root/dist/note-todo-$($config.version)-windows-x64-portable.zip" $prepareMode --download-only
if ($LASTEXITCODE -ne 0) { throw 'Portable archive signing failed' }
