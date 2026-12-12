"""Verify the keyboard's composited candidate strip, record rows and input-mode handoff."""
import json
from pathlib import Path
from statistics import median
import subprocess
import sys


def attachment(directory, title):
    groups = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
    matches = [item for group in groups for item in group.get("attachments", [])
               if title in item.get("suggestedHumanReadableName", "")]
    if not matches:
        raise ValueError(f"Missing XCTest attachment: {title}")
    return directory / matches[-1]["exportedFileName"]


def image(path, width, height):
    data = subprocess.check_output(["ffmpeg", "-v", "error", "-i", path, "-frames:v", "1", "-vf",
        f"scale={width}:{height}:flags=area", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"])
    if len(data) != width * height * 3:
        raise ValueError(f"Incomplete screenshot: {path}")
    return data


class Glyph:
    def __init__(self, gray, stride, box):
        self.stride = stride
        self.x, self.y, self.width, self.height = box
        patch = self.patch(gray, 0)
        self.reference_patch = patch
        bg = median(patch)
        bright = max(patch) - bg > bg - min(patch)
        contrast = max(max(patch) - bg, bg - min(patch))
        if contrast < 35:
            raise ValueError(f"No visible glyph inside {box}, contrast {contrast}")
        step = max(25, contrast * 0.38)
        self.table = bytes(255 if (n - bg if bright else bg - n) > step else 0 for n in range(256))
        ink = patch.translate(self.table)
        points = [(i % self.width, i // self.width) for i, p in enumerate(ink) if p]
        self.bounds = (max(x for x, _ in points) - min(x for x, _ in points) + 1,
                       max(y for _, y in points) - min(y for _, y in points) + 1)
        self.reference = int.from_bytes(ink, "big")
        self.bits = self.reference.bit_count()

    def correlation(self, gray, dy):
        # The keyboard backdrop can change luminance while the system blends
        # the two input modes. Compare the actual glyph at the same coordinates,
        # independently of any overall change in background brightness.
        a, b = self.reference_patch, self.patch(gray, dy)
        n = len(a)
        sa, sb = sum(a), sum(b)
        va = n * sum(x*x for x in a) - sa*sa
        vb = n * sum(y*y for y in b) - sb*sb
        if not va or not vb:
            return 0, 0
        covariance = n * sum(x*y for x, y in zip(a, b)) - sa*sb
        return covariance / (va * vb) ** .5, (vb/va) ** .5

    def patch(self, gray, dy):
        return b"".join(gray[(y + dy) * self.stride + self.x:(y + dy) * self.stride + self.x + self.width]
                        for y in range(self.y, self.y + self.height))

    def score(self, gray, dy):
        bits = int.from_bytes(self.patch(gray, dy).translate(self.table), "big")
        return 2 * (self.reference & bits).bit_count() / (self.bits + bits.bit_count())


class Surface:
    def __init__(self, directory, geometry_name, screenshot_name):
        self.rect = json.loads(attachment(directory, geometry_name).read_text(encoding="utf-8"))
        _, _, w, h = self.rect["screen"]
        self.width, self.height = round(w), round(h)
        self.rgb = image(attachment(directory, screenshot_name), self.width, self.height)
        gray = self.rgb[::3]
        ax, ay, aw, ah = self.rect["arrow"]
        cx, cy, cw, ch = self.rect["category"]
        if not (h/2 < ay < h - 120):
            raise ValueError(f"Invalid on-screen surface geometry: {self.rect}")
        self.arrow = Glyph(gray, self.width, (round(ax + aw/2) - 12, round(ay + ah/2) - 9, 24, 18))
        self.category = Glyph(gray, self.width, (round(cx + 3), round(cy + ch/2) - 14, round(cw - 6), 28))
        if "notice" in self.rect:
            x, y, nw, nh = self.rect["notice"]
            self.notice = Glyph(gray, self.width, (round(x + nw/2) - 40, round(y + nh/2) - 11, 80, 22))
            self.sample_bottom = round(y + nh + 24)
            return
        rx, ry, rw, rh = self.rect["row"]
        if rw <= w * .94:
            raise ValueError(f"Invalid on-screen row geometry: {self.rect}")
        self.sample_bottom = round(ry + 2.8 * rh)
        self.first_row = Glyph(gray, self.width, (round(rx + 8), round(ry + rh/2) - 12, 58, 24))
        if "secondRow" in self.rect:
            x, y, _, height = self.rect["secondRow"]
            self.second_row = Glyph(gray, self.width, (round(x + 8), round(y + height/2) - 12, 80, 24))

    def pixel(self, data, x, y):
        i = 3 * (round(y) * self.width + round(x))
        return tuple(data[i:i+3])


def appearance(directory):
    surface = Surface(directory, "ClipboardSurfaceGeometry", "ClipboardEmptySearch")
    native = image(attachment(directory, "NativeEmptySearch"), surface.width, surface.height)
    x, y, width, height = surface.rect["arrow"]
    row_height = surface.rect["row"][3]
    aw, ah = surface.arrow.bounds
    _, text_height = surface.category.bounds
    print(f"Category ink {text_height} pt, chevron {aw} × {ah} pt, row {row_height:g} pt", flush=True)
    if not (15 <= text_height <= 24 and 10 <= aw <= 19 and 5 <= ah <= 13 and width >= 43 and height >= 44):
        raise ValueError("The candidate text or the disclosure differs from the approved size")
    reference = surface.pixel(native, surface.width * .52, surface.height * .95)
    for index in range(4):
        for fraction in (.67, .82, .96):
            actual = surface.pixel(surface.rgb, surface.width * fraction, y + height + (index + .37) * row_height)
            if max(abs(a - b) for a, b in zip(actual, reference)) > 15:
                raise ValueError(f"Record {index + 1} at {fraction:g} has fill {actual}, native background {reference}")


class NativeKeys:
    shifts = sorted(range(-48, 49), key=abs)

    def __init__(self, directory, surface):
        rect = json.loads(attachment(directory, "NativeMotionGeometry").read_text(encoding="utf-8"))
        self.rgb = image(attachment(directory, "NativeMotionReference"), surface.width, surface.height)
        self.keys = []
        for key in ("q", "p"):
            x, y, w, h = rect[key]
            self.keys.append(Glyph(self.rgb[::3], surface.width, (round(x+w/2)-11, round(y+h/2)-12, 22, 24)))

    def visible(self, gray):
        # UIKit can collapse its suggestion bar before handing off the field.
        # Both native letters must move together. Clipboard has its own tighter check.
        return any(all(key.score(gray, shift) >= .54 for key in self.keys) for shift in self.shifts)

class Handoff:
    shifts = sorted(range(-10, 11), key=abs)

    def __init__(self, surface, native):
        self.surface, self.native = surface, native
        self.first = None
        self.offsets = []
        self.native_frames = 0
        self.last_native = None
        self.unclassified = 0

    def observe(self, frame, number):
        surface = self.surface
        gray = frame[::3]
        score, dy = max(((surface.arrow.score(gray, shift), shift) for shift in self.shifts), key=lambda pair: pair[0])
        if score >= .67:
            if surface.category.score(gray, dy) < .60:
                raise ValueError(f"Visible keyboard lost its category on frame {number}")
            if "notice" in surface.rect:
                if surface.notice.score(gray, dy) < .56:
                    # A low absolute score alone cannot separate a backdrop fade
                    # from a missing notice. Require a high-contrast match to the
                    # same glyphs, never a free search over rows or offsets.
                    correlation, ratio = surface.notice.correlation(gray, dy)
                    patch = surface.notice.patch(gray, dy)
                    contrast = max(patch) - min(patch)
                    if self.first is not None or correlation < .88 or ratio < .50 or contrast < 45:
                        raise ValueError(f"Empty notice missing on frame {number}, shift {dy}, "
                                         f"correlation={correlation:.3f}, contrast ratio={ratio:.3f}, range={contrast}")
                    print(f"Verified notice on first blended frame {number} with the same glyphs: correlation={correlation:.3f}, "
                          f"contrast ratio={ratio:.3f}, range={contrast}", flush=True)
            elif any(glyph.score(gray, dy) < .56 for glyph in (surface.first_row, surface.second_row)):
                raise ValueError(f"Visible keyboard lost a record on frame {number}")
            if self.first is None:
                self.first = number
            self.offsets.append(dy)
        elif self.first is not None:
            raise ValueError(f"Clipboard disappeared after it was visible on frame {number}")
        elif self.native.visible(gray):
            self.native_frames += 1
            self.last_native = number
        else:
            # A moving system keyboard still has keycaps or letters. A plain input
            # view between the two keyboards cannot count as a native frame.
            self.unclassified += 1
            top = round(surface.rect["arrow"][1]) + 4
            bottom = surface.sample_bottom
            samples = b"".join(gray[y*surface.width+10:(y+1)*surface.width-10:3] for y in range(top, bottom, 3))
            if max(samples) - min(samples) < 40:
                raise ValueError(f"Empty keyboard between the native keys and Clipboard on frame {number}")


def marker_present(frame, p, width, color):
    for dy in (0, 2, 4):
        for dx in (-20, -10, 0, 10, 20):
            at = p + 3 * (dy * width + dx)
            if any(abs(frame[at+i] - (255 if bit else 0)) > 65 for i, bit in enumerate(color)):
                return False
    return True


def inspect_recording(video, surface, native, empty):
    w, h = surface.width, surface.height
    decoder = subprocess.Popen(["ffmpeg", "-v", "error", "-i", video, "-an", "-vf",
        f"scale={w}:{h}:flags=area,settb=1/30,setpts=N", "-enc_time_base", "1:30", "-fps_mode", "passthrough",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"], stdout=subprocess.PIPE)
    tracks = {(True, False, True): Handoff(surface, native),
              (False, True, True): Handoff(empty, native),
              (False, True, False): Handoff(empty, native)}
    number = 0
    try:
        while frame := decoder.stdout.read(w*h*3):
            if len(frame) != w*h*3:
                raise ValueError("Incomplete video frame")
            # Require a wide saturated marker so a status icon can't start a pass.
            marker = round(w * .94) * 3
            for p in range(marker, (h // 3) * w * 3, w*3):
                if max(frame[p:p+3]) < 200 or min(frame[p:p+3]) > 60:
                    continue
                color = tuple(c > 180 for c in frame[p:p+3])
                # The fixture paints a solid 54 x 8 pt band. A battery icon or
                # two unrelated green pixels must not start the second pass.
                if color in tracks and marker_present(frame, p, w, color):
                    track = tracks[color]
                    try:
                        track.observe(frame, number)
                    except ValueError:
                        # Keep the actual failing frame. The movie may never be
                        # exported if the initial, full-rate inspection fails.
                        path = Path("build/screenshots/KeyboardMotion") / f"handoff-failure-{number}.ppm"
                        path.write_bytes(f"P6\n{w} {h}\n255\n".encode() + frame)
                        gray = frame[::3]
                        detail = ""
                        if hasattr(track.surface, "notice"):
                            score, shift = max((track.surface.notice.score(gray, d), d) for d in range(-32, 33))
                            patch = track.surface.notice.patch(gray, 0)
                            row_score = max(surface.first_row.score(gray, d) for d in range(-5, 6))
                            detail = (f", best notice score={score:.3f} at {shift} pt, "
                                      f"center contrast={max(patch) - min(patch)}, previous row score={row_score:.3f}")
                        print(f"Failed handoff: marker={color}, frame={number}, first={track.first}, "
                              f"last native={track.last_native}, Clipboard frames={len(track.offsets)}{detail}", flush=True)
                        raise
                    break
            number += 1
    finally:
        decoder.stdout.close()
        status = decoder.wait()
    for name, track in zip(("records", "empty #1", "empty #2"), tracks.values()):
        if status or track.native_frames < 1 or len(track.offsets) < 2:
            raise ValueError(f"Incomplete {name} handoff: decoder={status}, system frames={track.native_frames}, Clipboard frames={len(track.offsets)}")
        travel = max(track.offsets) - min(track.offsets)
        if travel > 4:
            raise ValueError(f"Visible categories moved by {travel} pt")
        print(f"{name}: {track.native_frames} verified native frames, {track.unclassified} unclassified before entry, "
              f"then category and content visible on all {len(track.offsets)} Clipboard frames; vertical travel {travel} pt", flush=True)
    return list(tracks.values())


def check_blank_frame_controls(surface, native):
    top = round(surface.rect["arrow"][1])
    blank = surface.rgb[:top*surface.width*3] + bytes([128]) * ((surface.height-top)*surface.width*3)
    for sequence, expected in (([native.rgb, surface.rgb, blank, surface.rgb], "disappeared"),
                               ([native.rgb, blank, surface.rgb], "Empty keyboard")):
        track = Handoff(surface, native)
        try:
            for number, frame in enumerate(sequence):
                track.observe(frame, number)
        except ValueError as error:
            if expected not in str(error):
                raise
        else:
            raise ValueError("The detector accepted a single blank frame")
    print("Detected a single inserted blank frame both before and after Clipboard first appeared", flush=True)


def motion(directory, video, preview):
    surface = Surface(directory, "ClipboardMotionGeometry", "ClipboardMotionReference")
    native = NativeKeys(directory, surface)
    check_blank_frame_controls(surface, native)
    empty = Surface(directory, "EmptyMotionGeometry", "EmptyMotionReference")
    # Prove the detector catches a one-frame loss of just the empty label.
    erased = bytearray(empty.rgb)
    glyph = empty.notice
    for y in range(glyph.y, glyph.y + glyph.height):
        p = (y * empty.width + glyph.x) * 3
        erased[p:p+glyph.width*3] = erased[p-60:p-57] * glyph.width
    control = Handoff(empty, native)
    control.observe(empty.rgb, 0)
    try:
        control.observe(erased, 1)
    except ValueError as error:
        if "Empty notice missing" not in str(error):
            raise
    else:
        raise ValueError("The detector accepted a single missing empty notice")
    # Also reject loss on the very first Clipboard frame, including a patch
    # with all of the original contrast but the wrong letter positions.
    reversed_ink = bytearray(empty.rgb)
    for y in range(glyph.y, glyph.y + glyph.height):
        p = (y * empty.width + glyph.x) * 3
        row = empty.rgb[p:p+glyph.width*3]
        reversed_ink[p:p+glyph.width*3] = b"".join(row[q:q+3] for q in range(len(row)-3, -1, -3))
    # Make sure that the marker test excludes a pair of isolated pixels.
    band = bytearray(100 * 8 * 3)
    green = bytes([0, 255, 0])
    for x in (26, 50):
        band[x*3:x*3+3] = green
    if marker_present(band, 50 * 3, 100, (False, True, False)):
        raise ValueError("Two stray pixels marked a keyboard switch")
    for y in range(8):
        start = (100 * y + 23) * 3
        band[start:start+54*3] = green * 54
    if not marker_present(band, 50 * 3, 100, (False, True, False)):
        raise ValueError("The 54 pt fixture stripe was not detected")
    for missing in (erased, reversed_ink):
        try:
            Handoff(empty, native).observe(missing, 1)
        except ValueError as error:
            if "Empty notice missing" not in str(error):
                raise
        else:
            raise ValueError("The first frame was accepted without the correct notice")
    print("Detected a single missing empty notice with the category still visible", flush=True)
    tracks = inspect_recording(video, surface, native, empty)
    frames = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", video]))["frames"]
    # Include each handoff, including any intermediate keyboard before our first frame.
    # Expand held native frames before trimming the variable-rate simctl recording.
    spans = []
    for track in tracks:
        first = float(frames[track.first]["best_effort_timestamp_time"])
        native_time = float(frames[track.last_native]["best_effort_timestamp_time"])
        start = max(0, min(first - .5, native_time - .2))
        spans.append(f"between(t,{start:.4f},{first + 2:.4f})")
    selection = "+".join(spans)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", video, "-an", "-vf",
        f"fps=30,select='{selection}',setpts=N/(30*TB),scale=480:-2", "-c:v", "libx264",
        "-crf", "19", "-pix_fmt", "yuv420p", "-movflags", "+faststart", preview], check=True)
    inspect_recording(preview, surface, native, empty)


if __name__ == "__main__":
    mode, folder, *extra = sys.argv[1:]
    if mode == "appearance":
        appearance(Path(folder))
    elif mode == "motion":
        motion(Path(folder), *extra)
    else:
        raise SystemExit("Expected appearance or motion")
