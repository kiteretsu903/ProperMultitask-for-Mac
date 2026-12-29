from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


def application_info(name, executable, bundle_id, accessory):
    info = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                CFBundleIdentifier=bundle_id, CFBundlePackageType='APPL', CFBundleVersion='1',
                CFBundleShortVersionString='0.1.0', LSMinimumSystemVersion='14.0',
                NSHighResolutionCapable=True, LSUIElement=accessory,
                NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac=True,
                NSScreenCaptureUsageDescription='Capture window snapshots for taskbar previews.')
    if executable == 'ProperMultitask':
        info['CFBundleDevelopmentRegion'] = 'en'
        info['CFBundleLocalizations'] = ['en', 'zh-Hans']
        info['UTExportedTypeDeclarations'] = [dict(
            UTTypeIdentifier='app.mactaskbar.category-apps', UTTypeConformsTo=['public.data'],
            UTTypeDescription='ProperMultitask category app selection')]
    return info


def compile_icon(resources, minimum_version):
    icon = Path('Resources/ProperMultitask.icon')
    with tempfile.TemporaryDirectory() as temp:
        metadata = Path(temp) / 'Info.plist'
        subprocess.run([
            'xcrun', 'actool', '--platform', 'macosx', '--target-device', 'mac',
            '--minimum-deployment-target', minimum_version, '--app-icon', icon.stem,
            '--output-partial-info-plist', metadata, '--compile', resources, icon,
        ], check=True)
        return plistlib.loads(metadata.read_bytes())


def verify_build_metadata(executable):
    """Check every Mach-O architecture against the deployment target and selected SDK."""
    sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-version'], text=True).strip()
    output = subprocess.check_output(['xcrun', 'vtool', '-show-build', str(executable)], text=True)
    builds = re.findall(r'platform\s+(\S+)\s+minos\s+(\S+)\s+sdk\s+(\S+)', output)
    if not builds or any(row != ('MACOS', '14.0', sdk) for row in builds):
        raise ValueError(f'Unexpected build metadata for {executable}:\n{output}')
    return {'minimum': '14.0', 'sdk': sdk, 'architectures': len(builds), 'loadCommands': output}


def bundle_app():
    info = application_info('ProperMultitask', 'ProperMultitask', 'app.mactaskbar.local', True)
    path = Path('dist') / 'ProperMultitask.app' / 'Contents' / 'Info.plist'
    resources = path.parent / 'Resources'
    if resources.exists():
        shutil.rmtree(resources)
    resources.mkdir(parents=True)
    info.update(compile_icon(resources, info['LSMinimumSystemVersion']))
    shutil.copy2("LICENSE", resources / "LICENSE")
    shutil.copy2("Vendor/GenieWarpMesh/LICENSE", resources / "GenieWarpMesh-LICENSE.txt")
    shutil.copy2("LICENSES/Rectangle.txt", resources / "Rectangle-LICENSE.txt")
    for locale in ('en', 'zh-Hans'):
        shutil.copytree(
            Path('Sources/TaskbarCore/Resources') / f'{locale}.lproj',
            resources / f'{locale}.lproj',
        )
    path.write_bytes(plistlib.dumps(info))


if __name__ == '__main__':
    if len(sys.argv) >= 2 and sys.argv[1] == '--verify-metadata':
        targets = sys.argv[2:]
        if not targets:
            raise SystemExit('Usage: bundle.py --verify-metadata <executable> [...]')
        for target in targets:
            verify_build_metadata(target)
    else:
        bundle_app()
