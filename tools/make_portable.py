"""Build the portable (no-installer) download package for Sunshot.

Run after `tools\\build-windows.bat` (or an equivalent Release build):

    python tools\\make_portable.py

Produces, under dist/:
    Sunshot-<version>-portable-win-x64.zip   (primary, universal)
    Sunshot-<version>-portable-win-x64.7z    (smaller, if 7-Zip is installed)
    SHA256SUMS.txt

The archive contains a single `Sunshot/` folder with the exe, both DLLs,
data/, a `portable.txt` marker and a Chinese README. The marker makes
AppSettings store settings.json beside the executable instead of in
%APPDATA%. Build intermediates (CMake files, old archives, logs) are excluded.
"""

import datetime
import hashlib
import os
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUNNER = os.path.join(ROOT, "build", "windows", "manual", "runner")
FRESH_AOT = os.path.join(ROOT, "build", "windows", "app.so")
# Allow a fresh staging root when the default one cannot be removed (for
# example when a sandbox refuses recursive deletes). The archive layout is
# identical; only the temporary directory changes.
STAGE_ROOT = os.environ.get(
    "SUNSHOT_STAGE_ROOT", os.path.join(ROOT, "build", "portable"))
STAGE = os.path.join(STAGE_ROOT, "Sunshot")
DIST = os.path.join(ROOT, "dist")

REQUIRED = (
    "sunshot.exe",
    "flutter_windows.dll",
    "sunshot_native.dll",
    "native_assets.json",
    os.path.join("data", "app.so"),
    os.path.join("data", "icudtl.dat"),
    os.path.join("data", "flutter_assets", "AssetManifest.json"),
)

SEVEN_ZIP_CANDIDATES = (
    r"C:\Program Files\7-Zip\7z.exe",
    r"C:\Program Files (x86)\7-Zip\7z.exe",
    shutil.which("7z") or "",
)


def fail(message):
    raise SystemExit("[FAIL] " + message)


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def version():
    with open(os.path.join(ROOT, "pubspec.yaml"), "r", encoding="utf-8") as handle:
        match = re.search(r"^version:\s*(\S+)", handle.read(), re.MULTILINE)
    if not match:
        fail("cannot read version from pubspec.yaml")
    return match.group(1).replace("+", "-")


def readme_text(ver, built):
    return f"""Sunshot {ver} · Windows 便携版（绿色免安装）
构建日期：{built}
============================================================

【运行】
1. 把整个 Sunshot 文件夹解压到一个「可写」的普通目录，
   不要放在 C:\\Program Files 等需要管理员权限的位置。
2. 双击 sunshot.exe 即可，无需安装、无需管理员权限、不写系统目录。
3. 默认启动后最小化到系统托盘；左键托盘图标打开主界面，
   右键托盘图标可截图 / 退出。请勿只删除单个文件，整个文件夹才是程序。

【默认快捷键】
  Ctrl + Shift + A   区域截图
  Ctrl + Shift + W   窗口截图
  Ctrl + Shift + S   全屏截图
  PrintScreen        区域截图（可在设置里关闭）
  选区中：Enter 复制 / A 标注 / P 置顶 / S 保存 / R 重选 / Esc 退出
  选区确认后操作栏贴在截图区下方靠右；按 A 进入标注后工具条同样靠右。
  标注中：Esc 完成并返回选区，Del 删除选中标注，Ctrl+Z / Ctrl+Y 撤销重做
           M 切换马赛克工具

【标注与马赛克】
  按 A 进入就地标注后，工具条贴在截图区下方靠右，可选文字 / 线框 /
  直线 / 箭头 / 画笔 / 马赛克。
  马赛克：按 M 或点工具条「马赛克」→ 在画面上拖出要打码的区域即可，
  拖动时实时预览；工具条滑块可切换 8 / 16 / 28 px 三档块大小。
  打码是真实像素替换（按块求平均色），复制 / 保存 / 置顶后的图片里
  敏感内容已被抹平，不是一层可去掉的半透明遮盖。
  按 Esc 完成标注并回到选区工具条，此后的复制 / 置顶 / 保存都带标注。

【修改快捷键 / PrintScreen 组合】
  主界面 →「自定义快捷键」→ 点某一项右侧按钮 → 直接按住组合键即可录制。
  Windows 不向应用发送 PrintScreen 的「按下」消息，所以该键不能像普通键
  那样录制：请在录制框下半部分勾选 Ctrl / Alt / Shift / Win（默认已勾
  Ctrl），再点「使用 Ctrl + Print Screen」，即可把该动作绑定为
  Ctrl + Print Screen；也可按住修饰键后按下并松开 Print Screen，录制框
  会在松开时用当前修饰键状态还原组合。
  Win + Print Screen 由系统保留，设置阶段会被拦下。

【便携模式与配置】
  文件夹根目录的 portable.txt 是便携模式标记。
  存在时：配置文件写在程序目录的 settings.json，随文件夹一起搬走；
  删除它：改回 %APPDATA%\\Sunshot\\settings.json（普通安装行为）。
  设置项包含主题、DPI 显示信息、剪贴板画质、自动复制、开机自启、快捷键。

【开机自启】
  主界面 →「常规设置」→「开机自动启动」。
  开启后写入当前用户注册表
    HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\\Sunshot
  值为本文件夹中 sunshot.exe 的绝对路径，不需要管理员权限，
  Windows「任务管理器 → 启动应用」里也能看到。
  便携版移动到别的目录后，只要手动启动一次，路径会自动更新；
  关闭开关即删除该注册表值。若被企业策略禁止写入，界面会提示失败。

【卸载 / 清理】
  1. 托盘图标右键 → 退出；
  2. 若曾开启开机自启，先在主界面关闭该开关（或手动删除上述 Run 值）；
  3. 直接删除整个 Sunshot 文件夹即可。
  便携模式下不会在用户目录留下配置；非便携模式可另外删除
  %APPDATA%\\Sunshot\\settings.json。

【环境要求】
  Windows 10 / 11，64 位。若启动时提示缺少 MSVCP140.dll /
  VCRUNTIME140.dll，请安装 Microsoft Visual C++ 2015-2022
  运行库（VC_redist.x64.exe），多数系统已自带。
  截图保存位置为「图片 / Sunshot」。

【文件清单】
  sunshot.exe            Flutter Windows 启动器
  flutter_windows.dll    Flutter 引擎
  sunshot_native.dll     Win32 原生后端（截图 / 剪贴板 / 托盘 / 自启）
  data\\app.so            Dart AOT 代码
  data\\icudtl.dat        ICU 数据
  data\\flutter_assets\\   字体 / shader / 资源清单
  native_assets.json     原生资源清单
  portable.txt           便携模式标记
  README.txt             本说明

  压缩包完整性请用同目录下的 SHA256SUMS.txt 校验。
"""


def main():
    for rel in REQUIRED:
        path = os.path.join(RUNNER, rel)
        if not os.path.isfile(path) or os.path.getsize(path) == 0:
            fail("missing delivery file: " + path)
        print("PASS delivery file " + rel)

    # A stale AOT is the classic "the shipped exe runs old Dart code" trap.
    if os.path.isfile(FRESH_AOT):
        a, b = digest(FRESH_AOT), digest(os.path.join(RUNNER, "data", "app.so"))
        if a != b:
            fail("data/app.so does not match build/windows/app.so; rebuild first")
        print("PASS AOT matches freshly assembled app.so (" + a[:16] + "...)")
    else:
        print("NOTE build/windows/app.so not found; skipped AOT freshness check")

    if os.path.isdir(STAGE_ROOT):
        shutil.rmtree(STAGE_ROOT)
    os.makedirs(STAGE)
    os.makedirs(DIST, exist_ok=True)

    for rel in REQUIRED:
        target = os.path.join(STAGE, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copy2(os.path.join(RUNNER, rel), target)
    # Whole flutter_assets tree (fonts / shaders / package assets).
    src_assets = os.path.join(RUNNER, "data", "flutter_assets")
    dst_assets = os.path.join(STAGE, "data", "flutter_assets")
    if os.path.isdir(dst_assets):
        shutil.rmtree(dst_assets)
    shutil.copytree(src_assets, dst_assets)

    ver = version()
    built = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    with open(os.path.join(STAGE, "portable.txt"), "w", encoding="utf-8") as handle:
        handle.write(
            "Sunshot portable mode marker.\n"
            "Delete this file to store settings in %APPDATA%\\Sunshot instead.\n"
        )
    with open(os.path.join(STAGE, "README.txt"), "w", encoding="utf-8-sig") as handle:
        handle.write(readme_text(ver, built))

    staged_files = []
    for base, _, names in os.walk(STAGE):
        for name in names:
            staged_files.append(os.path.join(base, name))
    forbidden = [p for p in staged_files
                 if os.path.basename(p).lower().endswith((".7z", ".zip", ".pdb", ".log"))
                 or os.path.basename(p) == "cmake_install.cmake"]
    if forbidden:
        fail("build leftovers would be shipped: " + repr(forbidden))
    print("PASS staging clean (%d files, no build intermediates)" % len(staged_files))

    base_name = "Sunshot-%s-portable-win-x64" % ver
    zip_path = os.path.join(DIST, base_name + ".zip")
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for path in sorted(staged_files):
            arc = os.path.join("Sunshot", os.path.relpath(path, STAGE)).replace("\\", "/")
            archive.write(path, arc)
    with zipfile.ZipFile(zip_path) as archive:
        bad = archive.testzip()
        names = archive.namelist()
        needed = {"Sunshot/sunshot.exe", "Sunshot/sunshot_native.dll",
                  "Sunshot/data/app.so", "Sunshot/portable.txt", "Sunshot/README.txt"}
        if bad or not needed.issubset(set(names)):
            fail("zip integrity / contents check failed (bad=%r)" % bad)
    print("PASS zip integrity and required entries (%d entries)" % len(names))

    outputs = [zip_path]
    seven_zip = next((p for p in SEVEN_ZIP_CANDIDATES if p and os.path.isfile(p)), None)
    if seven_zip:
        seven_path = os.path.join(DIST, base_name + ".7z")
        if os.path.isfile(seven_path):
            os.remove(seven_path)
        result = subprocess.run(
            [seven_zip, "a", "-t7z", "-mx=9", "-bd", seven_path, STAGE],
            cwd=STAGE_ROOT, capture_output=True, text=True)
        if result.returncode != 0:
            print("NOTE 7-Zip failed (zip is still the deliverable): "
                  + result.stdout.strip()[-200:] + result.stderr.strip()[-200:])
        else:
            outputs.append(seven_path)
            print("PASS 7z archive created")

    sums = os.path.join(DIST, "SHA256SUMS.txt")
    # Force LF: on Windows the default newline translation writes CRLF, which
    # `sha256sum -c` (Git Bash / CI) mistakes for part of the filename.
    with open(sums, "w", encoding="utf-8", newline="\n") as handle:
        for path in outputs:
            handle.write("%s  %s\n" % (digest(path), os.path.basename(path)))
    print("\nPortable package ready:")
    for path in outputs:
        print("  %s  %.2f MiB  sha256=%s" %
              (path, os.path.getsize(path) / 1024 / 1024, digest(path)[:16] + "..."))
    print("  " + sums)
    return 0


if __name__ == "__main__":
    sys.exit(main())
