# Firr

A native macOS menu bar utility for screenshots, annotation, OCR, and clipboard history.

## Features

- Capture a region, window, screen, or scrolling content, and repeat the last capture.
- Annotate screenshots with arrows, shapes, text, step markers, freehand drawing, and highlights.
- Obscure sensitive information with blur or pixelation, crop images, and use color sampling and measurement tools.
- Recognize and copy text from images using local OCR.
- Browse and search clipboard and image history; copy items or paste them into another app.
- Configure shortcuts, capture behavior, history, and appearance.

## Versioning

Run `./script/bump-version.sh` once per new release and commit `Version.xcconfig`.
Versions use `YY.MMDD.build` (e.g. `26.1228.39`) with the Singapore date and a
continuous build number. Rebuilding the same release keeps its version.

## License

GNU General Public License v3.0 only. See [LICENSE](LICENSE).

Firr includes code derived from Maccy by Alex Rodionov and other MIT-licensed contributions. Their original copyright and license notices are preserved in [THIRD-PARTY-NOTICES](THIRD-PARTY-NOTICES).
