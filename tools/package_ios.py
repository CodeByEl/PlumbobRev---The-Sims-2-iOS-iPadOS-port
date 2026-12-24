"""Link libsims2_ios.a with ANGLE (Metal) and package clean The_Sims_2_iOS_Lite_v1.0.0.ipa for iPadOS."""
import os, plistlib, shutil, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/ios-arm64"
ANGLE_DIR = ROOT / "ios/third_party/angle/prebuilt/angle-ios"

def xcrun_path(tool, sdk="iphoneos"):
    return Path(subprocess.check_output(["xcrun", "--sdk", sdk, "--find", tool], text=True).strip())

def xcrun_sdk(sdk="iphoneos"):
    return Path(subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True).strip())

def main():
    os.chdir(ROOT)
    sdk_path = xcrun_sdk("iphoneos")
    clangxx = xcrun_path("clang++", "iphoneos")

    app_dir = OUT / "Payload/Sims2.app"
    if app_dir.exists():
        shutil.rmtree(app_dir)
    (app_dir / "Frameworks").mkdir(parents=True)

    shutil.copytree(ANGLE_DIR / "libEGL.xcframework/ios-arm64/libEGL.framework", app_dir / "Frameworks/libEGL.framework")
    shutil.copytree(ANGLE_DIR / "libGLESv2.xcframework/ios-arm64/libGLESv2.framework", app_dir / "Frameworks/libGLESv2.framework")

    # Música do launcher e arquivos de licença dentro do bundle .app
    for rel_src, dst_name in [
        ("ios/launcher_bgm.mp3", "launcher_bgm.mp3"),
        ("LICENSE", "LICENSE"),
        ("THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.md"),
    ]:
        src = ROOT / rel_src
        if src.is_file():
            shutil.copy2(src, app_dir / dst_name)

    version = os.environ.get("PLUMBOBREV_VERSION", "2.0.1").strip()
    major, minor, patch = (version.split(".") + ["0", "0"])[:3]
    build = os.environ.get("PLUMBOBREV_BUILD", "%d%02d%02d" % (int(major), int(minor), int(patch))).strip()

    info = {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": "Sims2",
        "CFBundleIdentifier": "www.vrkutak.com.ts2",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "The Sims 2",
        "CFBundleDisplayName": "The Sims 2",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "CFBundleLocalizations": ["en", "pt-BR", "es"],
        "LSRequiresIPhoneOS": True,
        "MinimumOSVersion": "15.0",
        "UIDeviceFamily": list([1, 2]),
        "UISupportedInterfaceOrientations": ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"],
        "UISupportedInterfaceOrientations~ipad": ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"],
        "UIRequiresFullScreen": True,
        "UIStatusBarHidden": True,
        "LSApplicationCategoryType": "public.app-category.games",
        "GCSupportsGameMode": True,
        "CFBundleIcons": {
            "CFBundlePrimaryIcon": {
                "CFBundleIconFiles": ["AppIcon60x60"],
                "UIPrerenderedIcon": True,
            }
        },
        "CFBundleIcons~ipad": {
            "CFBundlePrimaryIcon": {
                "CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"],
                "UIPrerenderedIcon": True,
            }
        },
        "UIFileSharingEnabled": True,
        "LSSupportsOpeningDocumentsInPlace": True,
        "UIApplicationSceneManifest": {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {
                "UIWindowSceneSessionRoleApplication": [
                    {"UISceneConfigurationName": "Default Configuration", "UISceneDelegateClassName": "Sims2SceneDelegate"}
                ]
            },
        },
    }
    icon_src = ROOT / "icon.png"
    if icon_src.is_file():
        for name, px in [
            ("AppIcon60x60@2x.png", 120),
            ("AppIcon60x60@3x.png", 180),
            ("AppIcon76x76@2x~ipad.png", 152),
            ("AppIcon83.5x83.5@2x~ipad.png", 167),
        ]:
            subprocess.run(["sips", "-s", "format", "png", "-z", str(px), str(px), str(icon_src), "--out", str(app_dir / name)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    with open(app_dir / "Info.plist", "wb") as f:
        plistlib.dump(info, f)

    exe = app_dir / "Sims2"
    link_cmd = [
        str(clangxx), "-target", "arm64-apple-ios15.0", "-isysroot", str(sdk_path),
        "-Wl,-dead_strip", "-Wl,-force_load", str(OUT / "libsims2_ios.a"),
        "-F" + str(app_dir / "Frameworks"), "-framework", "libEGL", "-framework", "libGLESv2",
        "-framework", "UIKit", "-framework", "Foundation", "-framework", "QuartzCore",
        "-framework", "Metal", "-framework", "AVFoundation", "-framework", "AudioToolbox",
        "-framework", "CoreGraphics",
        "-Wl,-rpath,@executable_path/Frameworks", "-lz", "-lm", "-lpthread", "-o", str(exe),
    ]
    res = subprocess.run(link_cmd, capture_output=True, text=True)
    if res.returncode != 0:
        print(res.stderr[-6000:])
        sys.exit(1)

    for item in [app_dir / "Frameworks/libEGL.framework", app_dir / "Frameworks/libGLESv2.framework", app_dir]:
        subprocess.run(["codesign", "--force", "--sign", "-", str(item)], check=False)

    ipa = OUT / "The_Sims_2_iOS_Lite_v1.0.0.ipa"
    if ipa.exists():
        ipa.unlink()
    subprocess.run(["zip", "-qry", str(ipa), "Payload"], cwd=OUT, check=True)
    print(f"Created clean {ipa} ({ipa.stat().st_size / 1e6:.1f} MB)", flush=True)

if __name__ == "__main__":
    main()
