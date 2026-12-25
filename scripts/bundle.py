from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile


def application_info(name, executable, bundle_id, accessory):
    info = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                CFBundleIdentifier=bundle_id, CFBundlePackageType='APPL', CFBundleVersion='1',
                CFBundleShortVersionString='0.1.0', LSMinimumSystemVersion='14.0',
                NSHighResolutionCapable=True, LSUIElement=accessory,
                NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac=True,
                NSScreenCaptureUsageDescription='Capture window snapshots for taskbar previews.')
    if executable == 'ProperTaskbar':
        info['CFBundleDevelopmentRegion'] = 'en'
        info['CFBundleLocalizations'] = ['en', 'zh-Hans']
        info['UTExportedTypeDeclarations'] = [dict(
            UTTypeIdentifier='app.mactaskbar.category-apps', UTTypeConformsTo=['public.data'],
            UTTypeDescription='ProperTaskbar category app selection')]
    return info


def compile_icon(resources, minimum_version):
    icon = Path('Resources/ProperTaskbar.icon')
    with tempfile.TemporaryDirectory() as temp:
        metadata = Path(temp) / 'Info.plist'
        subprocess.run([
            'xcrun', 'actool', '--platform', 'macosx', '--target-device', 'mac',
            '--minimum-deployment-target', minimum_version, '--app-icon', icon.stem,
            '--output-partial-info-plist', metadata, '--compile', resources, icon,
        ], check=True)
        return plistlib.loads(metadata.read_bytes())


if __name__ == '__main__':
    for name, executable, bundle_id, accessory in [
        ('ProperTaskbar', 'ProperTaskbar', 'app.mactaskbar.local', True),
        ('Taskbar Fixture', 'TaskbarFixture', 'app.mactaskbar.fixture', False),
    ]:
        info = application_info(name, executable, bundle_id, accessory)
        path = Path('dist') / f'{name}.app' / 'Contents' / 'Info.plist'
        if executable == 'ProperTaskbar':
            resources = path.parent / 'Resources'
            if resources.exists():
                shutil.rmtree(resources)
            resources.mkdir()
            info.update(compile_icon(resources, info['LSMinimumSystemVersion']))
            shutil.copy2("Vendor/GenieWarpMesh/LICENSE", resources / "GenieWarpMesh-LICENSE.txt")
            for locale in ('en', 'zh-Hans'):
                shutil.copytree(
                    Path('Sources/TaskbarCore/Resources') / f'{locale}.lproj',
                    resources / f'{locale}.lproj',
                )
        path.write_bytes(plistlib.dumps(info))
