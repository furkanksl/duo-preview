#!/usr/bin/env python3
"""Download Apple's iPhone Duo and iPhone 13 models and prepare them for the app."""

# Uses the Landscape pose and Apple source identified in Doan Labs' MIT-licensed
# scripts/prepare-model.py. See ../vendor/DUO-LICENSE.txt.

import argparse
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
from zipfile import BadZipFile, ZipFile


ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".references" / "iPhone_Duo_Star_White.usdz"
ASSETS = ROOT / "model" / "local"
SOURCE_URL = (
    "https://www.apple.com/105/media/us/iphone-duo/2026/"
    "9305e4b9-72d9-4c05-9381-b572adadd5e5/ar/"
    "iPhone_Duo_e-sim_Star-White_Variant.usdz"
)
IPHONE_13_CACHE = ROOT / ".references" / "iPhone_13_Starlight.usdz"
IPHONE_13_URL = (
    "https://www.apple.com/105/media/us/iphone-13/2021/"
    "19e0ebb3-0e17-4765-95af-c82bc827e02f/quick-look/"
    "iphone_13_starlight_5G_ios15.usdz"
)
MODEL_PRIM = "VozFyMVAwkoHjOE"
REQUIRED_MESHES = ("UXtsBZYlaUvHoEh", "hhgAIoCGsHXeDPY")
TEXTURE = re.compile(r"@[^@]*\.usdz\[([^\]]+)\]@")
IMAGE_TYPES = {".avif", ".jpeg", ".jpg", ".png", ".webp"}


def download(url, cache):
    if cache.is_file():
        return cache
    cache.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache.parent) as scratch:
        download = Path(scratch) / cache.name
        subprocess.run(
            [
                "curl", "-L", "--fail", "--silent", "--show-error",
                "--max-time", "90", "--output", str(download), url,
            ],
            check=True,
        )
        with ZipFile(download) as archive:
            members = archive.namelist()
            if not members or not members[0].endswith(".usdc"):
                raise ValueError("The Apple download does not contain the expected USD stage.")
        download.replace(cache)
    return cache


def prepare(source, usdcat):
    ASSETS.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ASSETS.parent) as scratch:
        work = Path(scratch)
        archive_path = work / "apple.usdz"
        archive_path.symlink_to(source.resolve())
        overlay = work / "landscape.usda"
        overlay.write_text(
            f'''#usda 1.0
(
    defaultPrim = "{MODEL_PRIM}"
    metersPerUnit = 0.01
    upAxis = "Y"
    subLayers = [@apple.usdz@]
)
over "{MODEL_PRIM}" (
    variants = {{
        string Pose = "Landscape"
    }}
)
{{
}}
''',
            encoding="utf-8",
        )
        flattened = work / "flattened.usda"
        subprocess.run(
            [usdcat, "--flatten", "--skipSourceFileComment", str(overlay), "-o", str(flattened)],
            check=True,
        )
        stage = flattened.read_text(encoding="utf-8")
        if any(f'def Mesh "{mesh}"' not in stage for mesh in REQUIRED_MESHES):
            raise ValueError("The flattened stage is missing the iPhone Duo display meshes.")

        generated = work / "local"
        textures = generated / "textures"
        textures.mkdir(parents=True)
        texture_files = {}
        with ZipFile(archive_path) as archive:
            def local_texture(match):
                member = match[1]
                filename = PurePosixPath(member).name
                if PurePosixPath(filename).suffix.lower() not in IMAGE_TYPES:
                    raise ValueError(f"Unexpected asset in the flattened USD stage: {member}")
                if filename not in texture_files:
                    (textures / filename).write_bytes(archive.read(member))
                    texture_files[filename] = member
                elif texture_files[filename] != member:
                    raise ValueError(f"Two USDZ textures share the filename {filename}.")
                return f"@textures/{filename}@"

            stage = TEXTURE.sub(local_texture, stage)

        if not texture_files:
            raise ValueError("No matching textures were found in the Apple USDZ.")
        flattened.write_text(stage, encoding="utf-8")
        subprocess.run(
            [usdcat, str(flattened), "-o", str(generated / "iPhone_Duo_Render.usdc")],
            check=True,
        )
        ASSETS.mkdir(exist_ok=True)
        (ASSETS / "textures").mkdir(exist_ok=True)
        for texture in textures.iterdir():
            texture.replace(ASSETS / "textures" / texture.name)
        (generated / "iPhone_Duo_Render.usdc").replace(ASSETS / "iPhone_Duo_Render.usdc")
        print(f"Prepared the unfolded iPhone Duo model with {len(texture_files)} local textures.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="use a local copy of Apple's Star White USDZ")
    args = parser.parse_args()
    usdcat = shutil.which("usdcat")
    if not usdcat:
        parser.exit(1, "Could not find usdcat. Install the macOS USD command line tools.\n")
    try:
        prepare(args.source or download(SOURCE_URL, CACHE), usdcat)
        # Nothing to choose or flatten in this one, so the app reads Apple's file as it is.
        shutil.copyfile(download(IPHONE_13_URL, IPHONE_13_CACHE), ASSETS / "iPhone_13.usdz")
        print("Prepared the iPhone 13 model.")
    except (OSError, ValueError, KeyError, BadZipFile, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Could not prepare Apple's models: {error}\n")


if __name__ == "__main__":
    main()
