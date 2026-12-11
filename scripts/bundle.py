from pathlib import Path
import plistlib
import shutil

def application_info(name, executable, bundle_id, accessory):
    info = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                CFBundleIdentifier=bundle_id, CFBundlePackageType='APPL', CFBundleVersion='1',
                CFBundleShortVersionString='0.1.0', LSMinimumSystemVersion='14.0',
                NSHighResolutionCapable=True, LSUIElement=accessory,
                NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac=True,
                NSScreenCaptureUsageDescription='Capture window snapshots for taskbar previews.')
    if executable == 'MacTaskbar':
        info['UTExportedTypeDeclarations'] = [dict(
            UTTypeIdentifier='app.mactaskbar.category-apps', UTTypeConformsTo=['public.data'],
            UTTypeDescription='Mac Taskbar category app selection')]
    return info


if __name__ == '__main__':
    for name, executable, bundle_id, accessory in [
        ('Mac Taskbar', 'MacTaskbar', 'app.mactaskbar.local', True),
        ('Taskbar Fixture', 'TaskbarFixture', 'app.mactaskbar.fixture', False),
    ]:
        info = application_info(name, executable, bundle_id, accessory)
        path = Path('dist') / f'{name}.app' / 'Contents' / 'Info.plist'
        path.write_bytes(plistlib.dumps(info))

    resources = Path("dist/Mac Taskbar.app/Contents/Resources")
    if resources.exists():
        shutil.rmtree(resources)
    resources.mkdir(parents=True)

    shutil.copy2("Vendor/GenieWarpMesh/LICENSE", resources / "GenieWarpMesh-LICENSE.txt")

