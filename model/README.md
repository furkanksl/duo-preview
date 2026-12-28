# Phone models

Generate the local device assets with the macOS USD command-line tools and Python 3.

```sh
python3 scripts/prepare-model.py
```

This downloads Apple's Star White eSIM USDZ, selects its Landscape pose, and prepares a compact USD file with its original textures. The download is cached under `.references/`. The renderer uses the generated files under `model/local/`. Both paths are ignored by Git. Use `--source /path/to/iPhone_Duo_Star_White.usdz` to reuse a local copy.

It also downloads the Starlight iPhone 13 from Apple's 2021 product page, which the app uses unchanged as `model/local/iPhone_13.usdz`. [Apple USDZ](https://www.apple.com/105/media/us/iphone-13/2021/19e0ebb3-0e17-4765-95af-c82bc827e02f/quick-look/iphone_13_starlight_5G_ios15.usdz)

The fold deformation and measured display coordinates are adapted from the MIT-licensed Doan Labs Duo simulator. The original hardware geometry and textures come from Apple. [Doan Labs repository](https://github.com/doan-labs/duo) · [Apple USDZ](https://www.apple.com/105/media/us/iphone-duo/2026/9305e4b9-72d9-4c05-9381-b572adadd5e5/ar/iPhone_Duo_e-sim_Star-White_Variant.usdz)

The Doan Labs license is in [vendor](../vendor/).
