#!/usr/bin/env python3
"""Package the Windows app, updater and offline OCR for direct execution."""
import argparse
from pathlib import Path
import zipfile
from configure import ROOT, config
from windows_ocr import FILES as OCR_FILES

FILES = ('ClipboardNotes.exe', 'WinSparkle.dll', 'WinSparkle-LICENSE') + tuple('ocr/' + name for name in OCR_FILES)

def package(build, output):
    for name in FILES:
        if not (build / name).is_file():
            raise ValueError('Missing runtime file: ' + name)
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
        for name in FILES:
            archive.write(build / name, name)
        archive.writestr('使用说明.txt', 'note-todo 便携版\n\n解压到可写文件夹，双击 ClipboardNotes.exe 即可运行，无需安装。\n请保留 WinSparkle.dll 和 ocr 文件夹，离线提取文字所需模型已随包提供。\n内部 EXE 名称用于兼容旧版自动更新；应用名称为 note-todo。\n首次使用在程序目录保存数据；已有旧数据时沿用旧库，自定义位置仍需保留。\n备份时请保留整个文件夹和自定义数据目录。\n升级前退出程序，勿覆盖或删除数据库与定位文件；推荐使用应用内检查更新。\n')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=ROOT / 'platforms/windows/build/Release')
    args = parser.parse_args()
    output = ROOT / 'dist' / ('note-todo-' + config()['version'] + '-windows-x64-portable.zip')
    package(args.build_dir, output)
    print('Portable download:', output)
