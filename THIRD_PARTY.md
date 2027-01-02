# Third-party code and licenses

ProperMultitask is distributed under `GPL-3.0-only`. The full GNU GPL v3 text is in [LICENSE](LICENSE).

| Component | Inspected revision | Reused/adapted work | License |
| --- | --- | --- | --- |
| [GenieWarpMesh](https://github.com/usagimaru/GenieWarpMesh), usagimaru | `5a6f2a4460dde2c487b0ac4138aa479732ee8d90` | Vendored genie mesh package with local changes documented in [Vendor/GenieWarpMesh/LOCAL_CHANGES.md](Vendor/GenieWarpMesh/LOCAL_CHANGES.md). | MIT, [Vendor/GenieWarpMesh/LICENSE](Vendor/GenieWarpMesh/LICENSE) |
| [Rectangle](https://github.com/rxhanson/Rectangle), Ryan Hanson and contributors | `24496c1` | `WindowGestureAction` and `WindowGestureActionCategory` action catalog names, categories, and display titles aligned with Rectangle for `rectangle://` URL dispatch. | MIT, [LICENSES/Rectangle.txt](LICENSES/Rectangle.txt) |
| [Sparkle](https://github.com/sparkle-project/Sparkle) | `2.11.0` | In-app updates via the bundled Sparkle framework. | [MIT and included licenses](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE), bundled as `Sparkle-LICENSE.txt` |

## Runtime interoperability

Runtime interoperability with an installed Rectangle app (`com.knollsoft.Rectangle` preferences and `rectangle://` URL actions) uses macOS defaults and URL scheme dispatch without importing Rectangle's window manager implementation.

## Artwork

[Teal waves](https://unsplash.com/photos/teal-abstract-waves-with-shadows-QiQqHm8aaUM) by Pawel Czerwinski and [Waves for Days](https://unsplash.com/photos/a-close-up-of-a-black-and-blue-background-93fAkG89jPo) by Karsten Winegeart are used as the light and dark wallpapers in onboarding and settings under the [Unsplash License](https://unsplash.com/license).

[Porcelain](https://unsplash.com/photos/abstract-flowing-shapes-in-pastel-colors-lKEvGdP0Oig), [Apricot](https://unsplash.com/photos/abstract-pastel-render-NwQdzE6uvoE), and [Lagoon](https://unsplash.com/photos/curved-teal-paper-abstract-shapes-848z7lbCjoo) by Pawel Czerwinski appear in the README and social preview under the [Unsplash License](https://unsplash.com/license).
