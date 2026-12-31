# Security

## Report a vulnerability

Please email Bozhen Peng privately at [bozhenpeng93@gmail.com](mailto:bozhenpeng93@gmail.com). Keep security reports out of public issues.

Include your versions of ProperMultitask and macOS, what happened, the potential impact, and steps to reproduce it. Use sample content instead of real clipboard entries or private screenshots.

## Supported versions

Security fixes target the latest stable release.

## Permissions and storage

ProperMultitask requests control across apps to switch and arrange windows. Screen Recording access enables window previews. You can revoke either permission in System Settings.

ProperMultitask encrypts clipboard content with AES-GCM and keeps the master key in your Mac’s Keychain. The app stores the item type, size, timestamp, and favorite status without encrypting those fields.

See the [Privacy Policy](PRIVACY.md) for what the app stores and how to clear it.

## Downloads and updates

Look for official builds on [GitHub Releases](https://github.com/kiteretsu903/ProperMultitask-for-Mac/releases). ProperMultitask uses Sparkle to verify update signatures before installation.
