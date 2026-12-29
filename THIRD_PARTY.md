# Third-party code and licenses

ProperMultitask is distributed under `GPL-3.0-only`. The full GNU GPL v3 text is in [LICENSE](LICENSE).

| Component | Inspected revision | Reused/adapted work | License |
| --- | --- | --- | --- |
| [GenieWarpMesh](https://github.com/usagimaru/GenieWarpMesh), usagimaru | `5a6f2a4460dde2c487b0ac4138aa479732ee8d90` | Vendored genie mesh package with local changes documented in [Vendor/GenieWarpMesh/LOCAL_CHANGES.md](Vendor/GenieWarpMesh/LOCAL_CHANGES.md). | MIT, [Vendor/GenieWarpMesh/LICENSE](Vendor/GenieWarpMesh/LICENSE) |
| [Rectangle](https://github.com/rxhanson/Rectangle), Ryan Hanson and contributors | `24496c1` | `WindowGestureAction` and `WindowGestureActionCategory` action catalog names, categories, and display titles aligned with Rectangle for `rectangle://` URL dispatch. | MIT, [LICENSES/Rectangle.txt](LICENSES/Rectangle.txt) |

## Runtime interoperability

Runtime interoperability with an installed Rectangle app (`com.knollsoft.Rectangle` preferences and `rectangle://` URL actions) uses macOS defaults and URL scheme dispatch without importing Rectangle's window manager implementation.
