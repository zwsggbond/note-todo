Unicode True
!include "MUI2.nsh"
!include "FileFunc.nsh"
!ifndef BUILD_DIR
  !error "Pass /DBUILD_DIR=..."
!endif
!ifndef OUTPUT_FILE
  !error "Pass /DOUTPUT_FILE=..."
!endif
!ifndef APP_VERSION
  !error "Pass /DAPP_VERSION=..."
!endif
Name "note-todo"
OutFile "${OUTPUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\ClipboardNotes"
RequestExecutionLevel user
SetCompressor /SOLID lzma
VIProductVersion "${APP_VERSION}.0"
VIAddVersionKey /LANG=1033 "ProductName" "note-todo"
VIAddVersionKey /LANG=1033 "FileDescription" "note-todo Installer"
VIAddVersionKey /LANG=1033 "FileVersion" "${APP_VERSION}"
VIAddVersionKey /LANG=1033 "LegalCopyright" "note-todo contributors"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
Var Updating
Var OldExe
Var OldDLL

; Update only the named OCR files. A locked model must also roll back the
; EXE, WinSparkle and any components already replaced in a portable install.
!macro OCRFiles Action
  !insertmacro ${Action} "RapidOcrOnnx.dll" Engine
  !insertmacro ${Action} "ch_PP-OCRv3_det_infer.onnx" Detector
  !insertmacro ${Action} "ch_ppocr_mobile_v2.0_cls_infer.onnx" Classifier
  !insertmacro ${Action} "ch_PP-OCRv3_rec_infer.onnx" Recognizer
  !insertmacro ${Action} "ppocr_keys_v1.txt" Dictionary
  !insertmacro ${Action} "LICENSES.txt" Notices
!macroend

!macro StageOCR Name Id
  Var /GLOBAL Backup${Id}
  File "${BUILD_DIR}/ocr/${Name}"
!macroend

!macro UpdateOCR Name Id
  IfFileExists "$INSTDIR\ocr\${Name}" 0 new${Id}
    ClearErrors
    Rename "$INSTDIR\ocr\${Name}" "$INSTDIR\ocr\${Name}.previous"
    IfErrors rollback
    StrCpy $Backup${Id} "old"
    Goto copy${Id}
  new${Id}:
    StrCpy $Backup${Id} "new"
  copy${Id}:
    ClearErrors
    CopyFiles /SILENT "$PLUGINSDIR\payload\ocr\${Name}" "$INSTDIR\ocr"
    IfErrors rollback
!macroend

!macro RestoreOCR Name Id
  StrCmp $Backup${Id} "" skip${Id}
    Delete "$INSTDIR\ocr\${Name}"
    StrCmp $Backup${Id} "old" 0 skip${Id}
      Rename "$INSTDIR\ocr\${Name}.previous" "$INSTDIR\ocr\${Name}"
  skip${Id}:
!macroend

!macro CommitOCR Name Id
  StrCmp $Backup${Id} "old" 0 +2
    Delete "$INSTDIR\ocr\${Name}.previous"
!macroend

Function .onInit
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/UPDATE" $1
  IfErrors fresh
    StrCpy $Updating "1"
    ${GetOptions} $0 "/PID=" $1
    StrCmp $1 "" failed
    System::Call 'kernel32::OpenProcess(i 0x100000, i 0, i r1) p.r2'
    StrCmp $2 "0" processGone
    Goto waitForExit
  processGone:
    System::Call 'kernel32::GetLastError() i.r3'
    ; ERROR_INVALID_PARAMETER means the updater already exited. Other errors are fatal.
    StrCmp $3 "87" ready failed
  waitForExit:
    System::Call 'kernel32::WaitForSingleObject(p r2, i 60000) i.r3'
    System::Call 'kernel32::CloseHandle(p r2)'
    StrCmp $3 "0" ready failed
  fresh:
    ; Interactive installs must not overwrite a running application either.
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\ClipboardNotes.Windows") p.r2'
    StrCmp $2 "0" ready
    System::Call 'kernel32::CloseHandle(p r2)'
    MessageBox MB_OK|MB_ICONEXCLAMATION "请先退出 note-todo，再运行安装程序。" /SD IDOK
    Abort
  failed:
    MessageBox MB_OK|MB_ICONSTOP "应用尚未退出，未安装更新。请退出后重新运行安装程序。" /SD IDOK
    SetErrorLevel 1
    Abort
  ready:
FunctionEnd

Section "note-todo"
  InitPluginsDir
  SetOutPath "$PLUGINSDIR\payload"
  File "${BUILD_DIR}/ClipboardNotes.exe"
  File "${BUILD_DIR}/WinSparkle.dll"
  File "${BUILD_DIR}/WinSparkle-LICENSE"
  SetOutPath "$PLUGINSDIR\payload\ocr"
  !insertmacro OCRFiles StageOCR
  CreateDirectory "$INSTDIR"
  StrCpy $OldExe "0"
  StrCpy $OldDLL "0"
  ; Do not clean directories or touch notes.db, WAL files, or storage-location.sqlite.
  Delete "$INSTDIR\ClipboardNotes.exe.previous"
  Delete "$INSTDIR\WinSparkle.dll.previous"
  IfFileExists "$INSTDIR\ClipboardNotes.exe" 0 dll
    ClearErrors
    Rename "$INSTDIR\ClipboardNotes.exe" "$INSTDIR\ClipboardNotes.exe.previous"
    IfErrors failed
    StrCpy $OldExe "1"
  dll:
  IfFileExists "$INSTDIR\WinSparkle.dll" 0 install
    ClearErrors
    Rename "$INSTDIR\WinSparkle.dll" "$INSTDIR\WinSparkle.dll.previous"
    IfErrors rollback
    StrCpy $OldDLL "1"
  install:
    ClearErrors
    CopyFiles /SILENT "$PLUGINSDIR\payload\ClipboardNotes.exe" "$INSTDIR"
    IfErrors rollback
    CopyFiles /SILENT "$PLUGINSDIR\payload\WinSparkle.dll" "$INSTDIR"
    IfErrors rollback
    CreateDirectory "$INSTDIR\ocr"
    IfErrors rollback
    !insertmacro OCRFiles UpdateOCR
    !insertmacro OCRFiles CommitOCR
    CopyFiles /SILENT "$PLUGINSDIR\payload\WinSparkle-LICENSE" "$INSTDIR"
    StrCmp $Updating "1" restart
    ; New installed apps store data in LocalAppData. Portable updates keep their layout.
    FileOpen $0 "$INSTDIR\installed.flag" w
    FileClose $0
    ${GetParameters} $0
    ClearErrors
    ${GetOptions} $0 "/NOSHORTCUT" $1
    IfErrors 0 restart
    CreateShortcut "$SMPROGRAMS\note-todo.lnk" "$INSTDIR\ClipboardNotes.exe"
  restart:
    SetOutPath "$INSTDIR"
    ${GetParameters} $0
    ClearErrors
    ${GetOptions} $0 "/NORESTART" $1
    IfErrors 0 done
    Exec '"$INSTDIR\ClipboardNotes.exe"'
    Goto done
  rollback:
    ; Remove only files that we successfully backed up, or newly created payloads.
    !insertmacro OCRFiles RestoreOCR
    StrCmp $OldExe "1" restoreExe newExe
    restoreExe:
      Delete "$INSTDIR\ClipboardNotes.exe"
      Rename "$INSTDIR\ClipboardNotes.exe.previous" "$INSTDIR\ClipboardNotes.exe"
      Goto restoreDLL
    newExe:
      Delete "$INSTDIR\ClipboardNotes.exe"
    restoreDLL:
      StrCmp $OldDLL "1" 0 failed
      Delete "$INSTDIR\WinSparkle.dll"
      Rename "$INSTDIR\WinSparkle.dll.previous" "$INSTDIR\WinSparkle.dll"
  failed:
    MessageBox MB_OK|MB_ICONSTOP "安装失败，已尝试恢复原程序。本地便签数据未修改。请检查目录权限与磁盘空间。" /SD IDOK
    SetErrorLevel 1
    Quit
  done:
SectionEnd
