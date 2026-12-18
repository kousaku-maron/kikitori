# Third-party notices

This file lists the third-party code that is copied into this repository, and the model that the app downloads when the user asks for it. `README.md` lists the libraries that the app links.

## HaasCoreML

- Location: `Packages/HaasCoreML`
- Source: <https://github.com/third-intelligence/Haas-ASR>, folder `ondevice/coreml/swift`, revision `b4c7a4febb51c91ca8ec9d11e1851ae61022866c`
- Author: Third Intelligence
- License: Apache License 2.0 (`Packages/HaasCoreML/LICENSE`)
- Changes: token times, a choice of input windows, and availability from macOS 14.2. `Packages/HaasCoreML/README.md` lists them, and each changed file says so at its top.

## Haas-ja-v1.5-CoreML (INT8)

- Not in this repository and not in the app. The app downloads it from <https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML>, revision `d94a9ea278fe0b23d2e4fcc3c4d5e11d547ee061`, when the user presses the download button.
- Author: Third Intelligence
- License: Apache License 2.0

## Elsewhere in this repository

- `experiments/meet-speaker/THIRD_PARTY_NOTICES.md`: Vexa and Anarlog, whose Google Meet markers the app uses.
