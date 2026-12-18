"""Production files.c regression: run on Linux, build on Windows for Android.

Use --before PATH to confirm an unfixed files.c fails the same regression.
The Android default links the exact runtime objects selected by the native
build. --standalone supplies the same single-thread guest context as Linux.
"""
import argparse
from pathlib import Path
import subprocess
import platform
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', action='store_true', help='Run the Linux regression via WSL on Windows')
    parser.add_argument('--before', type=Path)
    parser.add_argument('--standalone', action='store_true', help='Android fixture with the single-thread guest context; no shared object cache needed')
    args = parser.parse_args()
    if args.host and platform.system() == 'Windows':
        command = ['wsl', '--cd', str(ROOT), '--', 'python3', '-B', 'tools/check_downloads_guard.py']
        if args.before:
            before = subprocess.check_output(['wsl', '--', 'wslpath', '-u', str(args.before.resolve())], text=True).strip()
            command += ['--before', before]
        subprocess.run(command, cwd=ROOT, check=True)
        return
    if platform.system() == 'Linux':
        output = ROOT / 'build/test/downloads-guard' / ('host-before' if args.before else 'host-check')
        output.parent.mkdir(parents=True, exist_ok=True)
        command = ['clang', '-D_GNU_SOURCE', '-DVOID_DESKTOP_TEST', '-DDOWNLOADS_GUARD_HOST',
                   '-O1', '-g', '-ffunction-sections', '-fdata-sections', '-Wno-macro-redefined',
                   '-Iandroid/host', '-Iandroid/runtime', 'tools/test_downloads_guard.c',
                   'android/host/dircache.c', 'android/host/readcache.c', 'android/host/strings.c',
                   'android/host/iostat.c', 'android/host/zip_files.c', 'android/launcher/native/zipmount.c',
                   '-Wl,--gc-sections', '-Wl,-z,nostart-stop-gc', '-Wl,--wrap=void_module_exe_base',
                   '-pthread', '-ldl', '-o', str(output)]
        if args.before:
            command += ['-DDOWNLOADS_GUARD_SOURCE="' + args.before.resolve().as_posix() + '"']
        subprocess.run(command, cwd=ROOT, check=True)
        result = subprocess.run([str(output)], cwd=ROOT, text=True, capture_output=True)
        output.with_suffix('.log').write_text(result.stdout + result.stderr +
                                             '\nHOST_RETURN_CODE=' + str(result.returncode) + '\n', encoding='utf-8')
        print(result.stdout.strip())
        if result.returncode:
            print(result.stderr, file=sys.stderr, end="")
        raise SystemExit(result.returncode)
    import build_android as B
    if args.standalone:
        output = ROOT / 'build/test/downloads-guard' / 'standalone'
        output.parent.mkdir(parents=True, exist_ok=True)
        command = [str(B.CLANG), '--target=' + B.TARGET, '-D_GNU_SOURCE', '-DDOWNLOADS_GUARD_HOST',
                   '-O2', '-ffunction-sections', '-fdata-sections', '-Wno-macro-redefined',
                   '-Iandroid/host', '-Iandroid/runtime', 'tools/test_downloads_guard.c',
                   'android/host/dircache.c', 'android/host/readcache.c', 'android/host/strings.c',
                   'android/host/iostat.c', 'android/host/zip_files.c', 'android/launcher/native/zipmount.c',
                   '-Wl,--gc-sections', '-Wl,-z,nostart-stop-gc', '-Wl,--wrap=void_module_exe_base',
                   '-Wl,-z,max-page-size=16384', '-ldl', '-o', str(output)]
        subprocess.run(command, cwd=ROOT, check=True)
        print(output)
        return
    output = B.ROOT / 'build/test/downloads-guard' / ('before' if args.before else 'check')
    output.parent.mkdir(parents=True, exist_ok=True)
    objects = [Path(line.strip().strip('"')) for line in (B.ROOT / 'build/arm64/link.rsp').read_text().splitlines() if line.strip()]
    objects = [obj for obj in objects if obj.stem != 'files']
    response = output.with_suffix('.rsp')
    response.write_text('\n'.join('"' + obj.as_posix() + '"' for obj in objects), encoding='utf-8')
    command = [str(B.CLANG), *B.HOST_FLAGS, '-DVOID_ANDROID_APP', '-c',
               str(B.ROOT / 'tools/test_downloads_guard.c'), '-o', str(output.with_suffix('.o'))]
    if args.before:
        command += ['-DDOWNLOADS_GUARD_SOURCE="' + args.before.resolve().as_posix() + '"']
    subprocess.run(command, cwd=B.ROOT, check=True)
    subprocess.run([str(B.CLANGXX), '--target=' + B.TARGET, '-static-libstdc++',
                    str(output.with_suffix('.o')), '@' + str(response), '-o', str(output),
                    '-Wl,--gc-sections', '-Wl,-z,nostart-stop-gc', '-Wl,-z,max-page-size=16384', '-Wl,--wrap=void_module_exe_base',
                    '-lm', '-lz', '-ldl', '-llog', '-landroid', '-lEGL', '-lGLESv3', '-lOpenSLES', '-laaudio'],
                   cwd=B.ROOT, check=True)
    print('PASS Android Downloads guard fixture compiled and linked:', output)
    print('Run with --host for Linux regression execution via WSL, or run the fixture on a leased device.')
    print('Optional: append bench for the 1000-package I/O timing control.')


if __name__ == '__main__':
    main()
