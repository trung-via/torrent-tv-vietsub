"""Bounded PGS -> timed text acquisition prototype (no provider/TV effects).

Use FFmpeg's PGS decoder, not video frames. SUP timestamps are 90 kHz.
The prefix contains only closed displays; it is never a full-film claim.
"""
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import tempfile

MAX_SUP = 32 * 1024 * 1024
MAX_CUES = 8
MAX_WIDTH = 4096
MAX_HEIGHT = 2160


class BitmapOCRUnavailable(ValueError):
    pass


def fail(code):
    raise BitmapOCRUnavailable("BITMAP_OCR_" + code)


@dataclass(frozen=True)
class BitmapCue:
    start_ms: int
    end_ms: int
    text: str


def closed_prefix(raw, *, max_cues=MAX_CUES):
    """Return SUP through a complete END and closed (start, stop) 90k ticks.

    Never invent an end time for the last open display. Epoch/palette/object
    assembly is handled by the FFmpeg decoder, not by individual OCR calls.
    """
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_SUP:
        fail("SUP_SIZE")
    if type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES:
        fail("CUE_LIMIT")
    pos = 0
    pcs = None
    active = None
    last = -1
    spans = []
    safe = 0
    while pos < len(raw):
        if pos + 13 > len(raw) or raw[pos:pos+2] != b"PG":
            fail("SUP_HEADER")
        pts = int.from_bytes(raw[pos+2:pos+6], "big")
        kind = raw[pos+10]
        size = int.from_bytes(raw[pos+11:pos+13], "big")
        end = pos + 13 + size
        if end > len(raw):
            fail("SUP_TRUNCATED")
        body = raw[pos+13:end]
        if kind == 0x16:
            if pcs is not None or len(body) < 11:
                fail("PCS_INVALID")
            w = int.from_bytes(body[:2], "big")
            h = int.from_bytes(body[2:4], "big")
            if not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT:
                fail("CANVAS_LIMIT")
            if pts < last:
                fail("PTS_ORDER")
            pcs = pts, bool(body[10])
        elif kind == 0x80:
            if pcs is None or body:
                fail("DISPLAY_END_INVALID")
            stamp, visible = pcs
            if active is not None and stamp > active:
                spans.append((active, stamp))
                if len(spans) == max_cues:
                    return raw[:end], tuple(spans)
            active = stamp if visible else None
            last = stamp
            pcs = None
            safe = end
        elif kind not in (0x14, 0x15, 0x17):
            fail("SEGMENT_UNSUPPORTED")
        pos = end
    if not spans:
        fail("NO_CLOSED_CUES")
    return raw[:safe], tuple(spans)


_FRAME = re.compile(r"\bn:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:")


def read_gray_crop(raw):
    """FFmpeg PGM -> inverted, cropped PGM with white margin for OCR."""
    try:
        magic, dims, depth, pixels = raw.split(b"\n", 3)
        w, h = map(int, dims.split())
    except (ValueError, TypeError):
        fail("PGM_HEADER")
    if magic != b"P5" or depth != b"255" or not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT or len(pixels) != w*h:
        fail("PGM_SIZE")
    left, top, right, bottom = w, h, 0, 0
    for y in range(h):
        row = pixels[y*w:(y+1)*w]
        if not row.strip(b"\0"):
            continue
        left = min(left, w-len(row.lstrip(b"\0")))
        right = max(right, len(row.rstrip(b"\0")))
        top = min(top, y)
        bottom = y+1
    if bottom <= top or right <= left:
        return None
    pad = 12
    width = right-left+2*pad
    height = bottom-top+2*pad
    white = b"\xff" * width
    invert = bytes(range(255, -1, -1))
    rows = [white]*pad
    for y in range(top, bottom):
        rows.append(b"\xff"*pad + pixels[y*w+left:y*w+right].translate(invert) + b"\xff"*pad)
    rows.extend([white]*pad)
    return f"P5\n{width} {height}\n255\n".encode("ascii") + b"".join(rows)


def _run(args, *, timeout, data=None):
    try:
        result = subprocess.run(args, input=data, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        fail("TOOL_UNAVAILABLE")
    if result.returncode:
        fail("TOOL_FAILED")
    return result


def tesseract_text(image, language, *, executable="tesseract"):
    if not isinstance(language, str) or not re.fullmatch(r"[a-z]{3}(?:_vert)?", language):
        fail("OCR_LANGUAGE")
    result = _run([executable, "stdin", "stdout", "-l", language, "--psm", "5" if language.endswith("_vert") else "6"], timeout=15, data=image)
    try:
        text = result.stdout.decode("utf-8", "strict").strip()
    except UnicodeError:
        fail("TEXT_ENCODING")
    if not text or "\0" in text or len(text.encode("utf-8")) > 65536:
        fail("TEXT_EMPTY_OR_INVALID")
    return text


def recognize_sup_prefix(raw, *, language, private_root, max_cues=MAX_CUES,
                         ffmpeg="ffmpeg", ocr=tesseract_text):
    """Decode and OCR only a bounded, closed prefix; input stays owner-local."""
    prefix, spans = closed_prefix(raw, max_cues=max_cues)
    if not isinstance(private_root, Path) or not private_root.is_absolute() or private_root.is_symlink() or not private_root.is_dir():
        fail("PRIVATE_ROOT")
    if not callable(ocr):
        fail("OCR_CALLBACK")
    with tempfile.TemporaryDirectory(prefix=".pgs-ocr-", dir=private_root) as tmp:
        folder = Path(tmp)
        src = folder/"source.sup"
        src.write_bytes(prefix)
        # showinfo timestamps map the decoder's duplicate/clear frames to
        # the real SUP timeline. Do not treat frame number as a cue number.
        frame_limit = 4*max_cues+8
        result = _run([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "info",
                       "-copyts", "-i", str(src), "-filter_complex",
                       "[0:s:0]format=gray,showinfo", "-fps_mode", "passthrough",
                       "-frames:v", str(frame_limit), "-c:v", "pgm", "-threads", "1",
                       str(folder/"frame-%05d.pgm")], timeout=30)
        log = result.stderr.decode("utf-8", "replace")
        if "config in time_base: 1/1000000," not in log:
            fail("DECODER_TIME_BASE")
        frames = [(int(n), int(t)) for n, t in _FRAME.findall(log)]
        if not frames or [n for n,_ in frames] != list(range(len(frames))):
            fail("DECODER_FRAME_MAP")
        files = sorted(folder.glob("frame-*.pgm"))
        if len(files) != len(frames) or len(files) > frame_limit:
            fail("DECODER_FRAME_COUNT")
        cues = []
        for start, stop in spans:
            pts = (start*1000000+45000)//90000
            # A duplicate at PTS-1 is a hold frame, not the new display.
            hits = [n for n,t in frames if t == pts]
            if not hits:
                fail("DISPLAY_FRAME_MISSING")
            frame = files[hits[-1]]
            if frame.stat().st_size > MAX_WIDTH*MAX_HEIGHT+128:
                fail("PGM_SIZE")
            image = read_gray_crop(frame.read_bytes())
            if image is None:
                fail("DISPLAY_EMPTY")
            text = ocr(image, language)
            if not isinstance(text, str) or not text.strip() or "\0" in text or len(text.encode("utf-8")) > 65536:
                fail("TEXT_EMPTY_OR_INVALID")
            a, b = (start+45)//90, (stop+45)//90
            if b <= a:
                fail("CUE_DURATION")
            cues.append(BitmapCue(a,b,text.strip()))
        return tuple(cues)
