"""Make the Workshop GIFs and stills from the filmed clip (needs Pillow).

    python tools/make-workshop-clips.py <run folder> --game <ProjectZomboid folder>
    python tools/make-workshop-clips.py <run folder> --game <ProjectZomboid folder> --poster-frame 186

The run folder is a DevTests run of the `page-clip` batch. The game's screenshots leave out the mouse pointer, so this
draws the game's own pointer where the clip had it. Choosing plays at normal speed and the hauling is sped up.
"""
import argparse
import math
import re
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
IMAGES = ROOT / "docs/images/workshop"
MOD = ROOT / "Contents/mods/AreaTasksMoveCorpseToCart/42"
PREVIEW_LIMIT = 520_000  # Steam counts the preview against the 1 MB of cloud storage each player has for this game
SPEED = {"start": 1, "menu": 1.3, "area": 1.3, "cart": 1.3, "work": 5, "done": 1}
PAGE_FRAME_MS, PREVIEW_FRAME_MS = 150, 180
# x, y, width, height on the 1280x720 screen.
PAGE_CROP = (300, 60, 880, 550)
POSTER_CROP = (460, 195, 340)  # x, y, side
PREVIEW_MENU_CROP, PREVIEW_CROP = (360, 80, 500, 500), (320, 90, 600, 600)


def read_run(run):
    """[(milliseconds, scene, x, y, is the button down, bodies loaded, picture)]"""
    frames = []
    for line in (run / "console.txt").read_text(encoding="utf-8", errors="replace").splitlines():
        found = re.search(r"\[film\] (\d+) (\d+) (\w+) (-?\d+) (-?\d+) (\w+) (\d+)", line)
        if found:
            number, ms, scene, x, y, button, loaded = found.groups()
            frames.append((int(ms), scene, int(x), int(y), button == "down", int(loaded),
                           run / "screenshots" / f"clip-{number}.png"))
    return frames


def retime(frames, speed, frame_ms, skip=lambda frame: False):
    """Picks frames so that playing one every frame_ms gives each scene its speed."""
    picked, clock, due = [], 0, 0
    for frame, after in zip(frames, frames[1:] + frames[-1:]):
        if skip(frame):
            continue
        if clock >= due:
            picked.append(frame)
            due += frame_ms
        clock += (after[0] - frame[0]) / speed[frame[1]]
        due = max(due, clock - frame_ms)
    return picked


def make_poster(picture):
    """The in-game poster, and the PNG the in-game uploader sends as the Workshop preview."""
    left, top, side = POSTER_CROP
    still = Image.open(picture).convert("RGB").crop((left, top, left + side, top + side))
    still.resize((512, 512), Image.LANCZOS).save(MOD / "poster.png", optimize=True)
    still.resize((256, 256), Image.LANCZOS).save(ROOT / "preview.png", optimize=True)


def compose(frame, crop, size, pointer):
    _, scene, x, y, is_down, _, path = frame
    image = Image.open(path).convert("RGB")
    if scene not in ("work", "done"):
        if is_down:
            ring = Image.new("RGBA", image.size, (0, 0, 0, 0))
            ImageDraw.Draw(ring).ellipse((x - 22, y - 22, x + 22, y + 22), outline=(255, 210, 60, 255), width=5)
            image.paste(ring, (0, 0), ring)
        image.paste(pointer, (x, y), pointer)
    left, top, width, height = crop
    return image.crop((left, top, left + width, top + height)).resize(size, Image.LANCZOS)


def changed_mask(frame, before, least):
    """White where any colour channel differs by more than `least`."""
    red, green, blue = ImageChops.difference(frame, before).split()
    return ImageChops.lighter(ImageChops.lighter(red, green), blue).point(lambda v: 255 if v > least else 0)


def pick_colours(pixels, count):
    side = int(math.sqrt(len(pixels)))
    sheet = Image.new("RGB", (side, side))
    sheet.putdata(pixels[:side * side])
    return sheet.quantize(count, method=Image.Quantize.MEDIANCUT).getpalette()[:count * 3]


def save_gif(frames, output, least, frame_ms, colours=255):
    """Stores only the pixels that change by more than `least` from one frame to the next."""
    # The highlights cover few pixels, so they get their own colours. Otherwise the green one turns grey.
    pixels, vivid = [], []
    for frame in frames[::2]:
        found = list(frame.resize((120, 120), Image.NEAREST).getdata())
        pixels += found
        vivid += [pixel for pixel in found if max(pixel) - min(pixel) > 110]
    entries = pick_colours(pixels, colours - 24) + pick_colours(vivid, 24)
    palette = Image.new("P", (1, 1))
    palette.putpalette(entries + entries[:3] * (256 - len(entries) // 3))  # the last index means "same as before"
    shown, written, durations = frames[0], [frames[0].quantize(palette=palette, dither=Image.Dither.NONE)], [frame_ms]
    for frame in frames[1:]:
        mask = changed_mask(frame, shown, least)
        if not mask.getbbox():
            durations[-1] += frame_ms
            continue
        shown = Image.composite(frame, shown, mask)
        indexed = frame.quantize(palette=palette, dither=Image.Dither.NONE)
        written.append(Image.composite(indexed, Image.new("P", frame.size, 255), mask))
        written[-1].putpalette(palette.getpalette())
        durations.append(frame_ms)
    durations[-1] += 900
    for image in written:
        image.info["transparency"] = 255
    written[0].save(output, save_all=True, append_images=written[1:], duration=durations, loop=0, transparency=255,
                    disposal=1, optimize=False)
    return output.stat().st_size, sum(durations) / 1000


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("run", type=Path)
    parser.add_argument("--game", type=Path, required=True)
    parser.add_argument("--poster-frame", type=int, help="make only the poster and preview.png, from this picture")
    args = parser.parse_args()
    if args.poster_frame is not None:
        make_poster(args.run / "screenshots" / f"clip-{args.poster_frame:04d}.png")
        return
    frames = read_run(args.run)
    pointer = Image.open(args.game / "media/ui/cursor_white.png").convert("RGBA")
    IMAGES.mkdir(parents=True, exist_ok=True)

    width, height = 600, round(600 * PAGE_CROP[3] / PAGE_CROP[2])
    page = [compose(frame, PAGE_CROP, (width, height), pointer) for frame in retime(frames, SPEED, PAGE_FRAME_MS)]
    print("load-cart.gif: %d bytes, %.1f s" % save_gif(page, IMAGES / "load-cart.gif", 10, PAGE_FRAME_MS, 128))

    # The preview starts with the pointer already in the menu and shows one body.
    submenu = next(f[0] for f in frames if f[1] == "area") - 1300
    one = next(f[0] for f in frames if f[5] == 1)
    short = retime(frames, {**SPEED, "area": 2, "cart": 2, "work": 8}, PREVIEW_FRAME_MS,
                   lambda f: f[0] < submenu or f[0] > one + 2600)
    for size, least in ((400, 12), (360, 12), (320, 12), (288, 12), (256, 12)):
        pictures = [compose(f, PREVIEW_MENU_CROP if f[1] == "menu" else PREVIEW_CROP, (size, size), pointer) for f in short]
        written, seconds = save_gif(pictures, ROOT / "preview.gif", least, PREVIEW_FRAME_MS, 80)
        if written < PREVIEW_LIMIT:
            break
    print(f"preview.gif: {size} px, {written} bytes, {seconds:.1f} s")


if __name__ == "__main__":
    main()
