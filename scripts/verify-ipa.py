import plistlib
import subprocess
import sys
from pathlib import Path


def read_plist(path):
    return plistlib.loads(path.read_bytes())


app = Path(sys.argv[1])
version = sys.argv[2]
mode = sys.argv[3]
assert mode in ("local", "resign")
plugins = list((app / "PlugIns").glob("*.appex"))
assert sorted(p.name for p in plugins) == ["ClipboardKeyboard.appex", "ClipboardStatus.appex"], plugins
keyboard = app / "PlugIns" / "ClipboardKeyboard.appex"
widget = app / "PlugIns" / "ClipboardStatus.appex"
status = read_plist(widget / "Info.plist")
host = read_plist(app / "Info.plist")
ext = read_plist(keyboard / "Info.plist")
assert host.get("UIBackgroundModes") == ["location"]
assert host.get("NSLocationWhenInUseUsageDescription")
assert host.get("NSLocationDefaultAccuracyReduced") is True
assert not host.get("NSLocationAlwaysAndWhenInUseUsageDescription")
assert not ext.get("UIBackgroundModes")
metadata = (app / "Metadata.appintents" / "extract.actionsdata").read_bytes()
for action in (b"SaveClipboardText", b"SkipClipboardChange", b"ToggleClipboardMonitor"):
    assert action in metadata, f"App Intent missing from {mode}: {action!r}"
assert host.get("NSSupportsLiveActivities") is True
assert status["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
assert status["CFBundleIdentifier"] == host["CFBundleIdentifier"] + ".status"
assert status["CFBundleVersion"] == host["CFBundleVersion"]
assert not status.get("UIBackgroundModes")
assert not status.get("NSLocationWhenInUseUsageDescription")
assert all("clipboard-collect" not in item.get("CFBundleURLSchemes", []) for item in host.get("CFBundleURLTypes", []))
assert ext["CFBundleIdentifier"] == host["CFBundleIdentifier"] + ".keyboard"
assert ext["CFBundleVersion"] == host["CFBundleVersion"]
assert ext["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.keyboard-service"
assert ext["NSExtension"]["NSExtensionAttributes"]["RequestsOpenAccess"] is True
assert ext["NSExtension"]["NSExtensionAttributes"]["PrimaryLanguage"] == "zh-Hans-x-cliphist"
assert ext["NSExtension"]["NSExtensionPrincipalClass"].endswith(".KeyboardViewController")
group = host["ClipboardAppGroup"]
assert group.startswith("group.")
for bundle, info in [(app, host), (keyboard, ext), (widget, status)]:
    binary = bundle / info["CFBundleExecutable"]
    assert info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
    assert info["MinimumOSVersion"] == "26.0"
    assert info["CFBundleShortVersionString"] == version
    if bundle != widget:
        assert info["ClipboardAppGroup"] == group
        assert info.get("ClipboardPrivateHistory", False) is (mode == "local")
    assert "ALTAppGroups" not in info, "signer metadata belongs to the re-signed package"
    assert "arm64" in subprocess.check_output(["lipo", "-archs", binary], text=True).split()
    subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
    xml = subprocess.check_output(["codesign", "--display", "--entitlements", "-", "--xml", bundle])
    entitlements = plistlib.loads(xml) if xml.strip() else {}
    if mode == "local" or bundle == widget:
        assert "com.apple.security.application-groups" not in entitlements
    else:
        assert entitlements["com.apple.security.application-groups"] == [group]
    assert not entitlements.get("get-task-allow")
    assert (bundle / "PrivacyInfo.xcprivacy").is_file()
    print(info["CFBundleIdentifier"], version, mode, "arm64 iPhoneOS")
