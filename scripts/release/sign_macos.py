#!/usr/bin/env python3
"""Sign and verify macOS bundles. Ad-hoc distribution is a separate release mode.

The local config contains a certificate SHA-1 fingerprint, keychain path and
password-file path. It never enters the client. No identity is created/rotated
and no system trust settings are changed by this script.
"""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
import plistlib
from pathlib import Path
import re
import subprocess
from configure import config

DEFAULT_CONFIG = Path.home() / '.config/note-todo-macos-signing/config.json'
BUNDLE_ID = 'com.clipboardnotes.app'


def run(args, secret=None):
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode:
        message = result.stderr.strip()
        if secret:
            message = message.replace(secret, '[redacted]')
        raise RuntimeError(Path(args[0]).name + ' failed: ' + message)
    return result.stdout + result.stderr


@contextmanager
def signing_search_path(keychain):
    # codesign --keychain still requires its certificate chain on the search list.
    # Serialize our own jobs and remove only the entry this job temporarily added.
    with open(keychain.parent / 'signing.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        previous = re.findall(r'"([^"]+)"', run(['security', 'list-keychains', '-d', 'user']))
        added = str(keychain) not in previous
        if added:
            run(['security', 'list-keychains', '-d', 'user', '-s', *previous, str(keychain)])
        try:
            yield
        finally:
            if added:
                current = re.findall(r'"([^"]+)"', run(['security', 'list-keychains', '-d', 'user']))
                run(['security', 'list-keychains', '-d', 'user', '-s',
                     *[entry for entry in current if entry != str(keychain)]])


def pinned_identity():
    identity = config().get('macos_community_certificate_sha1', '')
    if not re.fullmatch(r'[0-9a-fA-F]{40}', identity):
        raise ValueError('Missing or invalid pinned macOS community certificate')
    return identity.upper()


def signing_settings(config_path):
    if not config_path.is_file():
        raise ValueError('Persistent macOS signing identity missing: ' + str(config_path)
                         + '. Restore the existing identity or use build-swiftpm.sh --development for isolated testing.')
    settings = json.loads(config_path.read_text())
    identity = settings['identity']
    if not re.fullmatch(r'[0-9a-fA-F]{40}', identity):
        raise ValueError('Use the exact persistent certificate SHA-1 fingerprint')
    if identity.upper() != pinned_identity():
        raise ValueError('Signing identity differs from the pinned community certificate; do not rotate it')
    # Relative entries make the private signing directory portable across Macs.
    # Existing absolute paths and ~/... settings remain supported.
    keychain = (config_path.parent / Path(settings['keychain']).expanduser()).resolve()
    password_path = (config_path.parent / Path(settings['password_file']).expanduser()).resolve()
    if not keychain.is_file() or not password_path.is_file():
        raise ValueError('Signing keychain/password file missing; restore the existing identity')
    if password_path.stat().st_mode & 0o077:
        raise ValueError('Signing password file must be owner-only (0600)')
    identities = run(['security', 'find-identity', '-p', 'codesigning', str(keychain)])
    if not re.search(r'\b' + identity + r'\b', identities, re.IGNORECASE):
        raise ValueError('Pinned signing identity missing from keychain. Restore the existing certificate and private key.')
    return identity.upper(), keychain, password_path


def community_requirement(identity):
    return f'identifier "{BUNDLE_ID}" and certificate leaf = H"{identity.lower()}"'


def verify_community(app):
    # A valid signature alone also accepts ad-hoc code. Match the exact rule macOS
    # stores for this app, including its bundle ID and excluding per-build hashes.
    expected = community_requirement(pinned_identity())
    run(['codesign', '--verify', '--deep', '--strict', str(app)])
    requirement = run(['codesign', '-d', '-r-', str(app)])
    if 'designated => ' + expected not in requirement.splitlines():
        raise ValueError('Expected the fixed note-todo community certificate and bundle ID. '
                         'Refusing to install or package a different signing identity.')
    run(['codesign', '--verify', '--strict', '-R', '=' + expected, str(app)])


def verify_adhoc(app):
    """Only accept the release app with working update configuration."""
    run(['codesign', '--verify', '--deep', '--strict', str(app)])
    details = run(['codesign', '-d', '--verbose=4', str(app)]).splitlines()
    if 'Signature=adhoc' not in details or 'Identifier=' + BUNDLE_ID not in details:
        raise ValueError('Expected an ad-hoc signature with the release identifier')
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    data = config()
    expected = dict(CFBundleIdentifier=BUNDLE_ID, CFBundleShortVersionString=data['version'],
                    CFBundleVersion=str(data['build']), SUPublicEDKey=data['public_key'],
                    SUFeedURL=data['feed_base_url'] + '/macos-arm64.xml')
    if (any(info.get(k) != v for k, v in expected.items())
            or info.get('SUEnableAutomaticChecks') is not True
            or info.get('SUVerifyUpdateBeforeExtraction') is not True):
        raise ValueError('Incorrect release identity, version, or update configuration')


def sign_components(app, options, app_options=()):
    framework = app / 'Contents/Frameworks/Sparkle.framework'
    nested = framework / 'Versions/B'
    for component in (nested / 'XPCServices/Downloader.xpc', nested / 'XPCServices/Installer.xpc',
                      nested / 'Autoupdate', nested / 'Updater.app', framework, app):
        if not component.exists():
            raise ValueError('Missing bundle component: ' + str(component))
        extra = app_options if component == app else ()
        run(['codesign', '--force', *options, *extra, str(component)])


def sign(app, config_path):
    identity, keychain, password_path = signing_settings(config_path)
    password = password_path.read_text().strip()
    run(['security', 'unlock-keychain', '-p', password, str(keychain)], secret=password)
    with signing_search_path(keychain):
        # Different signing hosts may default to "certificate root" or "leaf".
        sign_components(app, ['--timestamp=none', '--keychain', str(keychain), '--sign', identity],
                        ['-r', '=designated => ' + community_requirement(identity)])
    verify_community(app)
    print('Persistent community signature verified; this is not Developer ID or notarization.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path)
    parser.add_argument('--adhoc', action='store_true', help='Community distribution without a certificate')
    parser.add_argument('--config', type=Path,
                        default=Path(os.environ.get('MACOS_SIGNING_CONFIG', str(DEFAULT_CONFIG))))
    action = parser.add_mutually_exclusive_group()
    action.add_argument('--check-config', action='store_true')
    action.add_argument('--verify', action='store_true', help='Check community identity without a private key')
    action.add_argument('--trusted', action='store_true', help='Sign with the configured Developer ID')
    args = parser.parse_args()
    if args.adhoc and (args.trusted or args.check_config):
        parser.error('Ad-hoc signing cannot use a certificate mode')
    try:
        if args.check_config:
            signing_settings(args.config.expanduser())
        elif not args.app:
            parser.error('--app is required for signing or verification')
        elif args.adhoc:
            app = args.app.resolve()
            if not args.verify:
                sign_components(app, ['--sign', '-', '--timestamp=none'])
            verify_adhoc(app)
        elif args.verify:
            verify_community(args.app.resolve())
        elif args.trusted:
            identity = os.environ.get('APPLE_SIGNING_IDENTITY')
            if not identity or identity == '-':
                raise ValueError('Set APPLE_SIGNING_IDENTITY to your Developer ID Application identity')
            sign_components(args.app.resolve(), ['--options', 'runtime', '--timestamp', '--sign', identity])
            run(['codesign', '--verify', '--deep', '--strict', str(args.app)])
        else:
            sign(args.app.resolve(), args.config.expanduser())
    except (ValueError, OSError, KeyError, RuntimeError) as error:
        parser.exit(1, str(error) + '\n')


if __name__ == '__main__':
    main()
