from pathlib import Path
import datetime
import hashlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


APP_ID = 'app.propermultitask.mac'
HELPER_ID = 'app.propermultitask.trash'


def application_info(name, executable, bundle_id, accessory):
    info = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                CFBundleIdentifier=bundle_id, CFBundlePackageType='APPL', CFBundleVersion='3',
                CFBundleShortVersionString='1.0.2', LSMinimumSystemVersion='14.0',
                NSHighResolutionCapable=True, LSUIElement=accessory,
                NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac=True,
                NSScreenCaptureUsageDescription='Capture window snapshots for taskbar previews.')
    if executable == 'ProperMultitask':
        info['CFBundleDevelopmentRegion'] = 'en'
        info['UTExportedTypeDeclarations'] = [dict(
            UTTypeIdentifier='app.propermultitask.category-apps', UTTypeConformsTo=['public.data'],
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


def bundle_app(sparkle, distribution):
    info = application_info('ProperMultitask', 'ProperMultitask', APP_ID, True)
    if distribution:
        import tomllib
        config = tomllib.loads(Path('release.toml').read_text())['sparkle']
        info.update(SUFeedURL=config['feed_url'], SUPublicEDKey=config['public_key'],
                    SUEnableAutomaticChecks=True, SUEnableSystemProfiling=False,
                    SUAllowsAutomaticUpdates=False, SUAutomaticallyUpdate=False,
                    SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                    SURequireFeedBundleIdentifier=True)
    path = Path('dist') / 'ProperMultitask.app' / 'Contents' / 'Info.plist'
    resources = path.parent / 'Resources'
    if resources.exists():
        shutil.rmtree(resources)
    resources.mkdir(parents=True)
    info.update(compile_icon(resources, info['LSMinimumSystemVersion']))
    framework = path.parent / 'Frameworks/Sparkle.framework'
    if framework.exists():
        shutil.rmtree(framework)
    shutil.copytree(sparkle / 'Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework',
                    framework, symlinks=True)
    shutil.copy2(sparkle / 'LICENSE', resources / 'Sparkle-LICENSE.txt')
    for wallpaper in ("Teal.avif", "Night.avif"):
        shutil.copy2(Path("Resources") / wallpaper, resources / wallpaper)
    shutil.copy2("LICENSE", resources / "LICENSE")
    shutil.copy2("Vendor/GenieWarpMesh/LICENSE", resources / "GenieWarpMesh-LICENSE.txt")
    shutil.copy2("LICENSES/Rectangle.txt", resources / "Rectangle-LICENSE.txt")
    for folder in sorted(Path('Sources/TaskbarCore/Resources').glob('*.lproj')):
        shutil.copytree(folder, resources / folder.name)
    path.write_bytes(plistlib.dumps(info))
    return framework


def signing_profile(identity, team):
    output = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
    identities = {digest: name for digest, name in re.findall(r'([A-F0-9]{40}) "([^"]+)"', output)
                  if name.startswith(('Apple Development:', 'Developer ID Application:'))
                  and (digest == identity.upper() or identity in (name, name.split(':')[0]))}
    identifier = f'{team}.{APP_ID}'
    folder = Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles'
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    matches = []
    for path in folder.glob('*.provisionprofile'):
        profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', path]))
        grants = profile['Entitlements']
        pattern = grants.get('com.apple.application-identifier', '')
        if grants.get('com.apple.developer.team-identifier') != team or profile['ExpirationDate'] <= now:
            continue
        if pattern != identifier and not (pattern.endswith('.*') and identifier.startswith(pattern[:-1])):
            continue
        for cert in profile['DeveloperCertificates']:
            # Keychain identity labels use the SHA-1 fingerprint of the leaf certificate.
            digest = hashlib.sha1(cert, usedforsecurity=False).hexdigest().upper()
            if digest in identities:
                matches.append((pattern == identifier, profile['ExpirationDate'], path, digest))
    if not matches:
        sys.exit(f'No matching identity and provisioning profile for {identifier} ({identity}). '
                 'Set PROPERMULTITASK_SIGN_IDENTITY=- for an ad-hoc test build.')
    _, _, path, digest = max(matches)
    return path, digest, identities[digest].startswith('Developer ID Application:')


def sign_app(identity, sparkle):
    daily = identity is None
    if daily:
        identity = subprocess.check_output(
            ['git', 'config', '--get', '--default', 'Apple Development', 'propermultitask.signingIdentity'],
            text=True).strip()
    app = Path('dist/ProperMultitask.app')
    helper = app / 'Contents/Helpers/TaskbarTrash'
    embedded = app / 'Contents/embedded.provisionprofile'
    sign = ['codesign', '--force', '--sign']
    helper_check = f'-R=identifier "{HELPER_ID}"'
    app_check = f'-R=identifier "{APP_ID}"'
    if identity == '-':
        distribution = False
        embedded.unlink(missing_ok=True)
        sign.append('-')
        app_options = []
    else:
        entitlements = Path('Resources/ProperMultitask.entitlements')
        team = plistlib.loads(entitlements.read_bytes())['com.apple.developer.team-identifier']
        profile, identity, distribution = signing_profile(identity, team)
        shutil.copyfile(profile, embedded)
        sign.extend([identity, '--options', 'runtime', '--timestamp' if distribution else '--timestamp=none'])
        app_options = ['--entitlements', entitlements]
        team_check = f' and certificate leaf[subject.OU] = "{team}"'
        helper_check += team_check
        app_check += (team_check + f' and entitlement["com.apple.application-identifier"] = "{team}.{APP_ID}"'
                      f' and entitlement["com.apple.developer.team-identifier"] = "{team}"')

    framework = bundle_app(sparkle, distribution and not daily)
    version = framework / 'Versions/Current'
    for item in ('XPCServices/Installer.xpc', 'XPCServices/Downloader.xpc', 'Autoupdate', 'Updater.app'):
        subprocess.run([*sign, version / item], check=True)
    subprocess.run([*sign, framework], check=True)
    subprocess.run([*sign, '--identifier', HELPER_ID, helper], check=True)
    subprocess.run([*sign, *app_options, app], check=True)
    verify = ['codesign', '--verify', '--strict']
    subprocess.run([*verify, helper_check, helper], check=True)
    subprocess.run([*verify, '--deep', app_check, app], check=True)


if __name__ == '__main__':
    if sys.argv[1:2] == ['--sign']:
        if len(sys.argv) not in (3, 4) or not sys.argv[2]:
            raise SystemExit('Usage: bundle.py --sign [identity] <sparkle-artifact>')
        sign_app(sys.argv[2] if len(sys.argv) == 4 else None, Path(sys.argv[-1]))
    elif len(sys.argv) >= 2 and sys.argv[1] == '--verify-metadata':
        targets = sys.argv[2:]
        if not targets:
            raise SystemExit('Usage: bundle.py --verify-metadata <executable> [...]')
        for target in targets:
            verify_build_metadata(target)
    else:
        raise SystemExit('Expected --sign or --verify-metadata')
