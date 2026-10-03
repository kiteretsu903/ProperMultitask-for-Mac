from pathlib import Path
import plistlib
import shutil

for name, executable, bundle_id, accessory in [
    ('Mac Taskbar', 'MacTaskbar', 'app.mactaskbar.local', True),
    ('Taskbar Fixture', 'TaskbarFixture', 'app.mactaskbar.fixture', False),
]:
    info = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                CFBundleIdentifier=bundle_id, CFBundlePackageType='APPL', CFBundleVersion='1',
                CFBundleShortVersionString='0.1.0', LSMinimumSystemVersion='14.0',
                NSHighResolutionCapable=True, LSUIElement=accessory,
                NSScreenCaptureUsageDescription='Capture window snapshots for taskbar previews and hide/restore animation.')
    path = Path('dist') / f'{name}.app' / 'Contents' / 'Info.plist'
    path.write_bytes(plistlib.dumps(info))

resources = Path("dist/Mac Taskbar.app/Contents/Resources")
resources.mkdir(parents=True,exist_ok=True)
shutil.copy2("Resources/LaunchpadRocket.png",resources / "LaunchpadRocket.png")

shutil.copy2("Vendor/GenieWarpMesh/LICENSE", resources / "GenieWarpMesh-LICENSE.txt")

