# Run on a Windows test machine after building the NSIS installer.
param([Parameter(Mandatory=$true)][string]$Installer)
$ErrorActionPreference = 'Stop'
$Installer = (Resolve-Path $Installer).Path
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ClipboardNotes-installer-' + [Guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    foreach ($scenario in @('portable-update', 'locked-dll-rollback', 'locked-model-rollback', 'fresh-install')) {
        $target = Join-Path $temp $scenario
        New-Item -ItemType Directory $target | Out-Null
        foreach ($name in @('notes.db','notes.db-wal','notes.db-shm','storage-location.sqlite')) {
            [IO.File]::WriteAllText((Join-Path $target $name), "sentinel-$name")
        }
        [IO.File]::WriteAllText((Join-Path $target 'ClipboardNotes.exe'), 'old-exe')
        [IO.File]::WriteAllText((Join-Path $target 'WinSparkle.dll'), 'old-dll')
        if ($scenario -ne 'fresh-install') {
            New-Item -ItemType Directory "$target/ocr" | Out-Null
            [IO.File]::WriteAllText("$target/ocr/RapidOcrOnnx.dll", 'old-engine')
            [IO.File]::WriteAllText("$target/ocr/ch_PP-OCRv3_rec_infer.onnx", 'old-model')
            [IO.File]::WriteAllText("$target/ocr/private.txt", 'sentinel')
        }
        $locked = $null
        $extra = ''
        if ($scenario -eq 'portable-update') {
            $oldProcess = Start-Process powershell -ArgumentList '-NoProfile -Command Start-Sleep -Seconds 3' -PassThru
            $extra = "/UPDATE /PID=$($oldProcess.Id)"
        }
        if ($scenario -eq 'locked-dll-rollback') {
            $locked = [IO.File]::Open("$target/WinSparkle.dll", 'Open', 'Read', 'Read')
        }
        if ($scenario -eq 'locked-model-rollback') {
            $locked = [IO.File]::Open("$target/ocr/ch_PP-OCRv3_rec_infer.onnx", 'Open', 'Read', 'Read')
        }
        try {
            $process = Start-Process $Installer -ArgumentList "/S /NORESTART /NOSHORTCUT $extra /D=$target" -PassThru
            if (!$process.WaitForExit(90000)) { $process.Kill(); throw 'Installer timeout' }
        } finally { if ($locked) { $locked.Dispose() } }
        foreach ($name in @('notes.db','notes.db-wal','notes.db-shm','storage-location.sqlite')) {
            if ([IO.File]::ReadAllText((Join-Path $target $name)) -ne "sentinel-$name") { throw "User data changed: $name" }
        }
        if ($scenario -ne 'fresh-install' -and [IO.File]::ReadAllText("$target/ocr/private.txt") -ne 'sentinel') {
            throw 'Installer modified unrelated OCR directory contents'
        }
        if ($scenario -like 'locked-*-rollback') {
            if ($process.ExitCode -eq 0) { throw 'Locked dependency unexpectedly accepted' }
            if ([IO.File]::ReadAllText("$target/ClipboardNotes.exe") -ne 'old-exe') { throw 'Rollback failed' }
            if ([IO.File]::ReadAllText("$target/WinSparkle.dll") -ne 'old-dll') { throw 'Updater rollback failed' }
            if ([IO.File]::ReadAllText("$target/ocr/RapidOcrOnnx.dll") -ne 'old-engine' -or
                [IO.File]::ReadAllText("$target/ocr/ch_PP-OCRv3_rec_infer.onnx") -ne 'old-model' -or
                (Test-Path "$target/ocr/ch_PP-OCRv3_det_infer.onnx")) { throw 'OCR rollback failed' }
        } else {
            if ($process.ExitCode -ne 0) { throw 'Installer failed' }
            if ([IO.File]::ReadAllText("$target/ClipboardNotes.exe.previous") -ne 'old-exe') { throw 'Backup not retained' }
            if ((Get-Item "$target/ClipboardNotes.exe").Length -lt 10000) { throw 'Executable not installed' }
            foreach ($name in @('RapidOcrOnnx.dll', 'ch_PP-OCRv3_det_infer.onnx', 'ch_PP-OCRv3_rec_infer.onnx',
                    'ch_ppocr_mobile_v2.0_cls_infer.onnx', 'ppocr_keys_v1.txt', 'LICENSES.txt')) {
                if ((Get-Item "$target/ocr/$name").Length -lt 10000) { throw "Missing OCR runtime: $name" }
            }
            if ($scenario -eq 'portable-update' -and (Test-Path "$target/installed.flag")) { throw 'Portable layout changed' }
        }
        Write-Host "Passed: $scenario"
    }
} finally { Remove-Item -Recurse -Force $temp }
