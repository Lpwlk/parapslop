#!/usr/bin/env python3
"""Downloads scanned ground materials (Poly Haven, CC0) and packs them for the real maps into Maps/materials/.
Usage: python3 tools/materials.py     Needs curl and ImageMagick.
relief.jpg: red = brightness around its own mean, green and blue = slope of the surface. warmth.jpg: how red or green a spot is.
The aerial photo gives the ground its colour, so the materials only carry what the photo is too coarse to show."""
import os, subprocess
from concurrent.futures import ThreadPoolExecutor
SIZE = 1024
# Same order as the layers in Look.photoGround
LAYERS = ["forrest_ground_01", "aerial_grass_rock", "forest_ground_04", "gravel_ground_01", "gray_rocks", "rock_face_03", "aerial_rocks_02", "snow_02", "asphalt_02"]

def layer(tmp, name):
    get = {}
    for kind in ("diff", "nor_gl"):
        f = get[kind] = f"{tmp}/{name}_{kind}.jpg"
        if not (os.path.exists(f) and os.path.getsize(f) > 5000):
            subprocess.run(["curl", "-sS", "-f", "-m", "120", "-o", f, f"https://dl.polyhaven.org/file/ph-assets/Textures/jpg/1k/{name}/{name}_{kind}_1k.jpg"], check=True)
    lum, warm, a, b = f"{tmp}/{name}_l.mpc", f"{tmp}/{name}_w.png", f"{tmp}/{name}_a.png", f"{tmp}/{name}_b.png"
    tile = ["-virtual-pixel", "tile"]
    # Brightness over its own wide average: no light and dark patches that would repeat from tile to tile. 0.5 is the mean.
    subprocess.run(["magick", get["diff"], "-strip", "-resize", f"{SIZE}x{SIZE}!", "-colorspace", "RGB", "-colorspace", "LinearGray", *tile,
                    "(", "+clone", "-resize", "25%", "-blur", "0x40", "-resize", f"{SIZE}x{SIZE}!", "-evaluate", "multiply", "2", ")", "-compose", "DivideSrc", "-composite", "-clamp", lum], check=True)
    subprocess.run(["magick", get["diff"], "-strip", "-resize", f"{SIZE}x{SIZE}!", "-fx", "0.5+(r-g)*1.5", "-channel", "R", "-separate", warm], check=True)
    mean = float(subprocess.run(["magick", warm, "-format", "%[fx:mean]", "info:"], capture_output=True, text=True, check=True).stdout)
    subprocess.run(["magick", warm, "-evaluate", "add", f"{(0.5 - mean) * 100}%", "-clamp", "-set", "colorspace", "Gray", b], check=True)
    subprocess.run(["magick", "(", lum, "-set", "colorspace", "sRGB", ")", "(", get["nor_gl"], "-strip", "-resize", f"{SIZE}x{SIZE}!", "-channel", "R", "-separate", "+channel", ")",
                    "(", get["nor_gl"], "-strip", "-resize", f"{SIZE}x{SIZE}!", "-channel", "G", "-separate", "+channel", ")", "-set", "colorspace", "sRGB", "-combine", a], check=True)
    return a, b

if __name__ == "__main__":
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    out, tmp = "Maps/materials", f"{os.environ.get('TMPDIR', '/tmp').rstrip('/')}/parapslop-materials"
    os.makedirs(out, exist_ok=True); os.makedirs(tmp, exist_ok=True)
    with ThreadPoolExecutor(4) as ex: got = list(ex.map(lambda n: layer(tmp, n), LAYERS))
    subprocess.run(["magick", *[a for a, _ in got], "-append", "-sampling-factor", "4:4:4", "-quality", "88", f"{out}/relief.jpg"], check=True)
    subprocess.run(["magick", *[b for _, b in got], "-append", "-quality", "82", f"{out}/warmth.jpg"], check=True)
    for f in ("relief.jpg", "warmth.jpg"): print(f, f"{os.path.getsize(f'{out}/{f}') / 1e6:.1f} MB")
