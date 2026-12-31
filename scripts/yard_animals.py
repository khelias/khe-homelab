#!/usr/bin/env python3
"""Look for animals in the nights a Hikvision recorder already holds.

Runs by hand on a PC with an NVIDIA card; a winter night is about 60 GB. Nothing
runs on the server and no picture leaves the PC by itself.

    python -m venv env
    env/Scripts/pip install hikload==1.2.1 megadetector==10.0.30 speciesnet==5.0.7
        (and torch for the card, https://pytorch.org)
    env/Scripts/python scripts/yard_animals.py fetch 2027-04-12     # the evening's date
    ... search 2027-04-12     crops around movement, detector, one line per find
    ... watch 2027-04-12 22:14:05-1200   frames before and after a find, before it gets a name
    ... page 2027-04-12 2027-04-13    one HTML file with every picture inside
    ... clip 2027-04-12 22:14 22:16   a film clip (Windows only)
Set OPENCV_FFMPEG_LOGLEVEL=-8 in the shell, or each jump into a file prints a page of warnings.

~/.config/khe/yard-animals.json, on the PC only:
    {"recorder": "http://<address>", "user": "<playback-only user>",
     "password_file": "<path>", "work": "<folder>", "country": "EST",
     "tracks": {"yard": {"id": 101, "skip_top": 0.2}}, "from": "21:00", "to": "05:30"}
"from" and "to" are dusk and dawn, so they change with the month. "skip_top" is
the share of that camera's picture with the clock, the sky and lamps. A track id
is the channel and 01: 101 is the main stream of channel 1.

Names go by hand into <work>/<camera>-<evening>/names.json, under the key that
`search` printed: {"22:14:05-1200": "Siil", "22:31:40-88": "vale"}. "vale" is a
false find; one without a name is shown as unclear. `search` goes on from where it
stopped: delete cut.json or raw.json in that folder to do that part again.

What the December 2026 trial taught, and the code relies on:
- Whole frames miss small and lying animals (a lying dog in 1 of 26 frames).
  MegaDetector v5a on full-resolution crops around movement saw it in all 26.
- SpeciesNet's "blank" removes rain. Its species names are wrong on infrared.
- A leaf that looks like a hedgehog lies still: a find whose picture is the same
  35 minutes earlier or later goes on a list of its own.
- The recorder writes local time with a "Z". It returns whole files.
"""
import argparse
import base64
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
import warnings
from datetime import datetime, timedelta
from pathlib import Path

CONFIG = Path.home() / ".config/khe/yard-animals.json"
FILE_TIME = "%Y-%m-%dT%H%M%SZ"
TILE = 640
SCALE = 4  # movement is looked for in a picture this many times smaller
FREE_GB = 10  # left over after a download
PERSON = 0.05  # a weak guess is enough to black out a picture of a person
PERSON_FIND = 0.1  # but not to drop a find: at 0.05 the dog was lost twice in one night
VISIT = timedelta(minutes=6)
STILL = timedelta(minutes=35)


class Night:
    def __init__(self, config, evening, camera):
        self.config, self.evening = config, evening
        self.camera = camera or next(iter(config["tracks"]))
        self.track = config["tracks"][self.camera]["id"]
        self.skip_top = config["tracks"][self.camera].get("skip_top", 0)
        self.dir = Path(config["work"]).expanduser() / f"{self.camera}-{evening}"
        self.video, self.tiles = self.dir / "video", self.dir / "tiles"
        self.start = datetime.fromisoformat(f"{evening}T{config['from']}")
        self.end = datetime.fromisoformat(f"{evening}T{config['to']}")
        if self.end <= self.start:
            self.end += timedelta(days=1)

    def files(self):
        return sorted((datetime.strptime(p.stem, FILE_TIME), p) for p in self.video.glob("*.mp4"))

    def at(self, clock):
        """HH:MM or HH:MM:SS of this night as a full time."""
        t, files = datetime.fromisoformat(f"{self.evening}T{clock}"), self.files()
        return t + timedelta(days=1) if t < (files[0][0] if files else self.start) else t

    def file_at(self, when):
        """The file running at that time and the seconds into it, or None."""
        before = [f for f in self.files() if f[0] <= when]
        return (before[-1][1], (when - before[-1][0]).total_seconds()) if before else None

    def frame(self, when):
        """The picture at that time, or None."""
        import cv2
        found = self.file_at(when)
        if not found:
            return None
        # The card's decoder makes a jump four times quicker.
        video = cv2.VideoCapture(str(found[0]), cv2.CAP_FFMPEG, [cv2.CAP_PROP_HW_ACCELERATION, cv2.VIDEO_ACCELERATION_ANY])
        frame = round(found[1] * video.get(cv2.CAP_PROP_FPS))
        if frame >= video.get(cv2.CAP_PROP_FRAME_COUNT):  # a jump past the end gives the last frame
            return None
        video.set(cv2.CAP_PROP_POS_FRAMES, frame)
        return video.read()[1]

    def load(self, name, default=None):
        path = self.dir / name
        if not path.exists():
            if default is None:
                sys.exit(f"{path} is missing: run search first")
            return default
        return json.loads(path.read_text(encoding="utf-8"))


def fetch(night, _):
    if datetime.now() < night.end:
        sys.exit("the night is not over: the recorder's open file would stay short")
    warnings.filterwarnings("ignore")
    from hikload import download
    c, stamp = night.config, "%Y-%m-%dT%H:%M:%SZ"
    password = Path(c["password_file"]).expanduser().read_text().strip()
    server = download.HikvisionServer(c["recorder"], c["user"], password, httptimeout=300)
    found = server.search_recordings(night.track, night.start.strftime(stamp), night.end.strftime(stamp))
    found.sort(key=lambda r: r["timeSpan"]["startTime"])
    if not found:
        sys.exit("the recorder has nothing for that night")
    night.video.mkdir(parents=True, exist_ok=True)
    target = lambda r: night.video / datetime.strptime(r["timeSpan"]["startTime"], stamp).strftime(f"{FILE_TIME}.mp4")
    size = lambda r: int(re.search(r"size=(\d+)", r["mediaSegmentDescriptor"]["playbackURI"])[1])
    needed = sum(size(r) for r in found if not target(r).exists()) / 1e9 + FREE_GB
    if shutil.disk_usage(night.dir).free < needed * 1e9:
        sys.exit(f"STOP: needs {needed:.0f} GB free")
    last = night.start
    for i, r in enumerate(found, 1):
        begin, end = (datetime.strptime(r["timeSpan"][k], stamp) for k in ("startTime", "endTime"))
        if (begin - last).total_seconds() > 10:
            print("GAP", last, begin)
        last = end
        path = target(r)
        if path.exists():
            continue
        for attempt in range(2):
            try:
                data = server.download_media(r["mediaSegmentDescriptor"]["playbackURI"])
                if len(data) < size(r):
                    raise OSError(f"{len(data)} of {size(r)} bytes")
                break
            except Exception as e:  # the recorder drops a connection now and then
                print("FAIL", path.name, type(e).__name__, e if isinstance(e, OSError) and not e.errno else "", flush=True)
                time.sleep(10)
        else:
            sys.exit("STOP: a file failed twice")
        part = path.with_suffix(".part")
        part.write_bytes(data)
        part.rename(path)
        print(f"{i}/{len(found)} {path.name}", flush=True)
    if (night.end - last).total_seconds() > 10:
        print("GAP", last, night.end)


def parse_crop(name):
    stem, ms, x, y = name[:-4].rsplit("_", 3)
    return datetime.strptime(stem, FILE_TIME) + timedelta(milliseconds=int(ms)), int(x), int(y)


def clamp(centre, side, size):
    """Where a piece of that side starts, around the centre and inside the picture."""
    return round(min(max(centre - side / 2, 0), size - side))


def margin(box):
    return max(box[2] - box[0], box[3] - box[1], 60) * 0.3


def cut_tiles(job):
    """One crop a second around each thing that moved, named <file>_<ms>_<x>_<y>.jpg; the frames read and promised."""
    import cv2
    import numpy as np
    path, out, skip_top = job
    cv2.setNumThreads(1)
    video = cv2.VideoCapture(str(path))
    fps = video.get(cv2.CAP_PROP_FPS)
    width, height = int(video.get(3)), int(video.get(4))
    window, i, step = [], 0, max(1, round(fps or 1))
    while video.grab():
        ok, picture = video.retrieve() if i % step == 0 else (False, None)
        if ok:
            small = cv2.resize(cv2.cvtColor(picture, cv2.COLOR_BGR2GRAY), (width // SCALE, height // SCALE), interpolation=cv2.INTER_AREA)
            window.append((picture, cv2.GaussianBlur(small, (3, 3), 0), i))
        i += 1
        if len(window) < 3:
            continue
        (_, before, _), (picture, now, at), (_, after, _) = window
        window.pop(0)
        moved = np.minimum(cv2.absdiff(now, before), cv2.absdiff(now, after))
        moved[: int(skip_top * height / SCALE)] = 0
        mask = cv2.morphologyEx((moved > 14).astype(np.uint8), cv2.MORPH_OPEN, np.ones((2, 2), np.uint8))
        count, _, stats, centres = cv2.connectedComponentsWithStats(cv2.dilate(mask, np.ones((5, 5), np.uint8)))
        taken = []
        for k in sorted(range(1, count), key=lambda k: -stats[k][4]):
            if len(taken) == 3:
                break
            w, h, area = stats[k][2:5]
            if area < 40 or max(w, h) > 4 * min(w, h):  # a rain streak is long and thin
                continue
            x, y = clamp(centres[k][0] * SCALE, TILE, width), clamp(centres[k][1] * SCALE, TILE, height)
            if any(abs(x - p) < 250 and abs(y - q) < 250 for p, q in taken):
                continue
            taken.append((x, y))
            name = f"{path.stem}_{round(at / fps * 1000):08d}_{x}_{y}.jpg"
            cv2.imwrite(str(out / name), picture[y:y + TILE, x:x + TILE], [cv2.IMWRITE_JPEG_QUALITY, 90])
    return path.name, i, max(0, int(video.get(cv2.CAP_PROP_FRAME_COUNT)))


def models(night):
    """The folder with the models and MegaDetector v5a in it; by its name it is downloaded."""
    folder = Path(night.config["work"]).expanduser() / "models"
    return folder, str(next(folder.rglob("*md_v5a.0.1.pt"), "MDV5A"))


def detect(night):
    (folder, v5a), temp = models(night), night.dir / "tmp"
    temp.mkdir(exist_ok=True)
    env = os.environ | {"KAGGLEHUB_CACHE": str(folder), "TORCH_HOME": str(folder), "TEMP": str(temp), "TMP": str(temp)}
    part = night.dir / "raw.part.json"
    with open(night.dir / "detect.log", "w") as log:
        done = subprocess.run([sys.executable, "-W", "ignore", "-m", "megadetector.detection.run_md_and_speciesnet", str(night.tiles),
                               str(part), "--detector_model", v5a, "--country", night.config.get("country", "EST"),
                               "--detector_batch_size", "4"], env=env, stdout=log, stderr=log)
    if done.returncode:
        sys.exit(f"the detector failed, see {night.dir / 'detect.log'}")
    images = json.loads(part.read_text(encoding="utf-8"))["images"]
    failed = sum(bool(i.get("failure")) for i in images)
    if failed:
        print(f"FAILED crops: {failed} of {len(images)}")
    if failed > len(images) / 100:
        sys.exit(f"too many, see {night.dir / 'detect.log'} and search again")
    part.replace(night.dir / "raw.json")


def overlap(a, b, margin=0):
    return a[0] - margin < b[2] and a[2] + margin > b[0] and a[1] - margin < b[3] and a[3] + margin > b[1]


def read_raw(raw):
    """(crop, time, its box, detections as (kind, confidence, box in the whole picture, species))."""
    species, kinds = raw.get("classification_categories", {}), raw["detection_categories"]
    for image in raw["images"]:
        if image.get("failure"):
            continue
        name = image["file"].replace("\\", "/").split("/")[-1]
        t, x, y = parse_crop(name)
        boxes = []
        for d in image.get("detections") or []:
            left, top, w, h = (v * TILE for v in d["bbox"])
            guess = d.get("classifications")
            boxes.append((kinds[d["category"]], d["conf"], (x + left, y + top, x + left + w, y + top + h), species[guess[0][0]] if guess else ""))
        yield name, t, (x, y, x + TILE, y + TILE), boxes


def pick(crops):
    """The best find a minute and place, away from people; the people's boxes; the crops with nothing in them."""
    def by_second(items):
        table = {}
        for t, box in items:
            table.setdefault(t.replace(microsecond=0), []).append(box)
        return table

    def persons(limit):
        return by_second((t, box) for _, t, _, boxes in crops for kind, conf, box, _ in boxes if kind == "person" and conf >= limit)

    def near(t, box, table, seconds, wider=0):
        t = t.replace(microsecond=0)
        return any(overlap(box, other, wider) for s in range(-seconds, seconds + 1) for other in table.get(t + timedelta(seconds=s), ()))

    people, sure = persons(PERSON), persons(PERSON_FIND)
    good = [(conf, t, name, box, guess) for name, t, _, boxes in crops for kind, conf, box, guess in boxes
            if kind == "animal" and conf >= 0.15 and guess != "blank" and not near(t, box, sure, 2, margin(box))]
    seen = by_second((t, box) for _, t, _, box, _ in good)
    # What was called blank or too weak stays in: only this list can show such a miss.
    empty = [name for name, t, whole, _ in crops if not near(t, whole, seen, 0) and not near(t, whole, people, 2)]
    minutes = {}
    for find in good:
        minutes.setdefault(find[1].replace(second=0, microsecond=0), []).append(find)
    finds = []
    for found in minutes.values():
        kept = []
        for f in sorted(found, reverse=True):
            if not any(overlap(f[3], k[3], TILE / 2) for k in kept):
                kept.append(f)
        finds += kept
    finds = [{"key": f"{t:%H:%M:%S}-{box[0]:.0f}", "conf": conf, "crop": name, "box": [round(v) for v in box], "guess": guess}
             for conf, t, name, box, guess in sorted(finds, key=lambda f: f[1])]
    return finds, [(t.isoformat(), box) for t, boxes in people.items() for box in boxes], empty


def is_still(job):
    """The same picture on the same spot 35 minutes earlier or later: a leaf, not an animal."""
    import cv2
    night, find = job
    t, (x0, y0, x1, y1) = parse_crop(find["crop"])[0], find["box"]
    m = round(max(x1 - x0, y1 - y0) * 0.25)
    now = night.frame(t)
    if now is None:
        return False
    patch = now[max(0, y0 - m):y1 + m, max(0, x0 - m):x1 + m]
    for way in (-1, 1):
        for more in (0, 20, 40):  # rain on the glass can blur one moment
            other = night.frame(t + way * (STILL + timedelta(seconds=more)))
            if other is not None:
                there = other[max(0, y0 - m - 4):y1 + m + 4, max(0, x0 - m - 4):x1 + m + 4]
                if cv2.matchTemplate(there, patch, cv2.TM_CCOEFF_NORMED).max() > 0.8:
                    return True
    return False


def search(night, _):
    from multiprocessing import Pool
    files = night.files()
    if not files:
        sys.exit("no video: run fetch first")
    cut, names = night.dir / "cut.json", [p.name for _, p in files]
    if list(night.load("cut.json", {})) != names:
        shutil.rmtree(night.tiles, ignore_errors=True)
        night.tiles.mkdir()
        (night.dir / "raw.json").unlink(missing_ok=True)
        with Pool(6) as pool:
            read = {}
            for i, (name, *frames) in enumerate(pool.imap_unordered(cut_tiles, [(p, night.tiles, night.skip_top) for _, p in files]), 1):
                print(f"movement {i}/{len(files)}", flush=True)
                read[name] = frames
        cut.write_text(json.dumps({n: read[n] for n in names}))
    for name, (got, promised) in night.load("cut.json").items():
        if not got or got < promised * 0.99:
            print(f"DAMAGED {name}: {got} of {promised} frames searched, fetch it again")
    if not (night.dir / "raw.json").exists():
        if any(night.tiles.iterdir()):
            detect(night)
        else:
            (night.dir / "raw.json").write_text('{"images": [], "detection_categories": {}}')
    crops = list(read_raw(night.load("raw.json")))
    finds, people, empty = pick(crops)
    with Pool(6) as pool:
        still = pool.map(is_still, [(night, f) for f in finds], chunksize=1)
    for f, f["still"] in zip(finds, still):
        print(f["key"], f"{f['conf']:.2f}", f["guess"], "STILL" if f["still"] else "", flush=True)
    (night.dir / "found.json").write_text(json.dumps({"finds": finds, "people": people, "empty": empty}), encoding="utf-8")
    print(f"{len(crops)} crops, {len(finds)} finds, {sum(f['still'] for f in finds)} of them still")


def watch(night, args):
    """A sheet of the find's surroundings through time; a frame with a person near stays black.

    The search looked only where something moved, so each frame is looked at again."""
    import cv2
    import numpy as np
    from megadetector.detection.run_detector import load_detector
    detector = load_detector(models(night)[1])
    found = night.load("found.json")
    find = next((f for f in found["finds"] if f["key"] == args.key), None) or sys.exit("no find under that key")
    (x0, y0, x1, y1), middle = find["box"], parse_crop(find["crop"])[0]
    height, width = night.frame(middle).shape[:2]
    side = round(min(max(4 * (x1 - x0), 4 * (y1 - y0), 300), height))
    x, y = clamp((x0 + x1) / 2, side, width), clamp((y0 + y1) / 2, side, height)
    people = [(datetime.fromisoformat(t), box) for t, box in found["people"]]
    cells = []
    for i in range(35):
        t = middle + timedelta(seconds=(i - 17) * args.step)
        hidden = any(abs((t - when).total_seconds()) <= 2 and overlap((x, y, x + side, y + side), box) for when, box in people)
        whole = None if hidden else night.frame(t)
        cell = np.zeros((230, 230, 3), np.uint8)
        if whole is not None:
            piece = whole[y:y + side, x:x + side]
            seen = detector.generate_detections_one_image(piece[:, :, ::-1].copy(), "piece", detection_threshold=PERSON)
            if "failure" not in seen and not any(d["category"] == "2" for d in seen["detections"]):
                cell = cv2.resize(piece, (230, 230))
        cv2.putText(cell, t.strftime("%H:%M:%S"), (4, 16), 0, 0.5, (255, 255, 255), 1)
        cells.append(cell)
    out = night.dir / f"watch-{args.key.replace(':', '')}.png"
    cv2.imwrite(str(out), np.vstack([np.hstack(cells[r:r + 7]) for r in range(0, 35, 7)]))
    print(out)


def picture(night, crop, box=None, height=300):
    from io import BytesIO
    from PIL import Image
    image = Image.open(night.tiles / crop).convert("RGB")
    if box:
        _, x, y = parse_crop(crop)
        m = margin(box)
        image = image.crop((max(0, box[0] - x - m), max(0, box[1] - y - m), min(TILE, box[2] - x + m), min(TILE, box[3] - y + m)))
    image = image.resize((max(1, round(image.width * height / image.height)), height))
    data = BytesIO()
    image.save(data, "JPEG", quality=88)
    return "data:image/jpeg;base64," + base64.b64encode(data.getvalue()).decode()


def visits(named):
    """(name, its finds), a new visit after six minutes without one of that name."""
    out, latest = [], {}
    for name, t, source in named:
        if name in latest and t - latest[name][-1][0] <= VISIT:
            latest[name].append((t, source))
        else:
            latest[name] = [(t, source)]
            out.append((name, latest[name]))
    return out


STYLE = """:root{color-scheme:light dark}:root[data-theme=light]{color-scheme:light}:root[data-theme=dark]{color-scheme:dark}*{box-sizing:border-box}
body{font:16px/1.5 system-ui;max-width:1100px;margin:0 auto;padding:16px}h2{margin:1.6em 0 .3em}h3{margin:1em 0 .3em;font-size:1rem}p{margin:.3em 0;max-width:65ch}
.row{display:flex;flex-wrap:wrap;gap:8px}figure{margin:0}img{height:170px;max-width:100%;border-radius:6px;display:block}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(160px,1fr));gap:8px}.grid img{height:auto;width:100%}figcaption{font-size:.85rem;opacity:.75}"""


def page(nights, args):
    """What the person looks at: the random empty crops first, since only they can show a miss."""
    from html import escape

    def row(items, label, css="row"):
        return f"<div class={css}>" + "".join(f'<figure><img src="{source}" alt=""><figcaption>{label(t)}</figcaption></figure>' for t, source in items) + "</div>"

    day = lambda t: f"{t.day}.{t.month} kell {t:%H.%M}"
    checks, animals, rest = [], [], {"Ebaselged": [], "Paigal püsinud asjad": [], "Valed leiud": []}
    for night in nights:
        found, names = night.load("found.json"), night.load("names.json", {})
        for key in names.keys() - {f["key"] for f in found["finds"]}:
            print(f"{night.evening}: the name {names[key]} under {key} has no find any more")
        random.seed(night.evening)
        some = random.sample(found["empty"], min(len(found["empty"]), -(-args.checks // len(nights))))
        checks += [(parse_crop(crop)[0], picture(night, crop)) for crop in some]
        named = []
        for f in found["finds"]:
            t, source, name = parse_crop(f["crop"])[0], picture(night, f["crop"], f["box"]), names.get(f["key"])
            if name == "vale":
                rest["Valed leiud"].append((t, source))
            elif name:
                named.append((name, t, source))
            else:
                rest["Paigal püsinud asjad" if f["still"] else "Ebaselged"].append((t, source))
        animals.append(f"<h2>Öö {night.start.day}.{night.start.month} vastu {night.end.day}.{night.end.month}</h2>")
        for name, items in visits(named):
            span = "-".join(dict.fromkeys(f"{t:%H.%M}" for t in (items[0][0], items[-1][0])))
            animals.append(f"<h3>{escape(name)} {span}</h3>" + row(items[:6], "{:%H.%M}".format))
        if not named and all(f["still"] or f["key"] in names for f in found["finds"]):
            animals.append("<p>Loomi ei leitud.</p>")
    parts = ["<h1>Kes aias käis</h1><h2>Kas midagi jäi märkamata?</h2>",
             f"<p>{len(checks)} juhuslikku hetke, kus midagi liikus, aga looma ei leitud. Kui näed siin looma, ütle selle kuupäev ja kellaaeg.</p>",
             row(sorted(checks), day, "grid"), *animals]
    parts += [f"<h2>{title}</h2>" + row(items, day) for title, items in rest.items() if items]
    out = nights[0].dir.parent / f"leht-{nights[0].evening}.html"
    head = f'<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kes aias käis</title><style>{STYLE}</style>'
    out.write_text(f'<!DOCTYPE html><html lang="et"><head>{head}</head><body>{"".join(parts)}</body></html>', encoding="utf-8")
    print(out, round(out.stat().st_size / 1e6, 1), "MB")


def clip(night, args):
    """Cut by Windows' own encoder, since OpenCV's writes 40 Mbit/s whatever it is asked."""
    import cv2
    begin, end = night.at(args.begin), night.at(args.end)
    path, start = night.file_at(begin) or sys.exit("no video at that time")
    video = cv2.VideoCapture(str(path))
    fps = video.get(cv2.CAP_PROP_FPS)
    length = video.get(cv2.CAP_PROP_FRAME_COUNT) / fps
    stop = min(start + (end - begin).total_seconds(), length)
    if start >= stop:
        sys.exit("no video at that time")
    out = night.dir / "clips" / begin.strftime(f"{FILE_TIME}.mp4")
    out.parent.mkdir(exist_ok=True)
    subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(Path(__file__).with_name("yard_animals_clip.ps1")),
                    str(path.resolve()), str(out.resolve()), str(start), str(stop), str(int(video.get(3))), str(int(video.get(4))), str(round(fps))], check=True)
    print(out, f"{stop - start:.0f} s" + (": the recorder's file ended there, cut the rest from the next minute" if stop == length else ""))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--camera", help="a name under tracks in the config, the first by default")
    verbs = parser.add_subparsers(dest="verb", required=True)

    def verb(name, run, **evening):
        added = verbs.add_parser(name)
        added.set_defaults(run=run)
        added.add_argument("evening", help="YYYY-MM-DD, the evening the night begins", **evening)
        return added

    verb("fetch", fetch)
    verb("search", search)
    v = verb("watch", watch)
    v.add_argument("key", help="as search printed it")
    v.add_argument("--step", type=float, default=2, help="seconds between frames")
    v = verb("page", page, nargs="+")
    v.add_argument("--checks", type=int, default=50, help="random crops without a find, over all nights")
    v = verb("clip", clip)
    v.add_argument("begin", help="HH:MM or HH:MM:SS")
    v.add_argument("end")
    args = parser.parse_args()
    config = json.loads(CONFIG.read_text(encoding="utf-8"))
    if args.verb == "page":
        page([Night(config, e, args.camera) for e in args.evening], args)
    else:
        args.run(Night(config, args.evening, args.camera), args)


if __name__ == "__main__":
    main()
