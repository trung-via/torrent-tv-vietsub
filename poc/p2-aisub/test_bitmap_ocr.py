"""Offline PGS acquisition tests, generated graphics only."""
import struct
import shutil
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "p2-sub-discovery"))
from owner_bitmap_ocr import (
    BitmapOCRUnavailable, BitmapCue, closed_prefix, read_gray_crop,
    recognize_sup_prefix, tesseract_text,
)


def u16(n):
    return n.to_bytes(2, "big")


def packet(ms, kind, body=b""):
    return b"PG" + struct.pack(">IIBH", ms*90, ms*90, kind, len(body)) + body


def display(ms, oid, *, visible=True):
    # A synthetic 8x4 bitmap with a palette and one rectangle.
    pcs = u16(1920)+u16(1080)+b"\x10"+u16(oid)+b"\x80\x00\x00"
    if not visible:
        return packet(ms, 0x16, pcs+b"\x00")+packet(ms, 0x80)
    pcs += b"\x01"+u16(oid)+b"\0\0"+u16(20)+u16(20)
    window = b"\x01\x00"+u16(20)+u16(20)+u16(8)+u16(4)
    palette = b"\x00\x00\x00\x10\x80\x80\x00\x01\xeb\x80\x80\xff"
    # Use solid white runs; decoder, not OCR, is the real path under test.
    rle = (b"\0\x88\x01\0\0")*4
    obj = u16(oid)+b"\0\xc0"+(len(rle)+4).to_bytes(3,"big")+u16(8)+u16(4)+rle
    return b"".join(packet(ms,k,v) for k,v in (
        (0x16,pcs),(0x17,window),(0x14,palette),(0x15,obj),(0x80,b"")))


def fixture():
    return (display(1000,1)+display(3000,2,visible=False)
            +display(4000,3)+display(6000,4,visible=False))


class BitmapOCRTests(unittest.TestCase):
    def test_closed_display_timing_and_limit(self):
        raw = fixture()
        self.assertEqual(closed_prefix(raw)[1], ((90000,270000),(360000,540000)))
        prefix, spans = closed_prefix(raw, max_cues=1)
        self.assertEqual(prefix, display(1000,1)+display(3000,2,visible=False))
        self.assertEqual(spans, ((90000,270000),))

    def test_open_tail_is_not_fabricated(self):
        raw = fixture()+display(7000,5)
        self.assertEqual(closed_prefix(raw)[1], closed_prefix(fixture())[1])
        with self.assertRaisesRegex(BitmapOCRUnavailable,"NO_CLOSED_CUES"):
            closed_prefix(display(1000,1))

    def test_invalid_and_truncated_inputs(self):
        for raw, reason in ((b"x","SUP_HEADER"), (fixture()[:-1],"SUP_HEADER"),
                            (display(4000,1)+display(1000,2,visible=False),"PTS_ORDER")):
            with self.subTest(reason=reason), self.assertRaisesRegex(BitmapOCRUnavailable,reason):
                closed_prefix(raw)
        with self.assertRaisesRegex(BitmapOCRUnavailable,"CUE_LIMIT"):
            closed_prefix(fixture(),max_cues=9)
        with self.assertRaisesRegex(BitmapOCRUnavailable,"OCR_LANGUAGE"):
            tesseract_text(b"x","-bad")

    def test_crop_ignores_black_and_retains_inverted_pixels(self):
        self.assertIsNone(read_gray_crop(b"P5\n2 2\n255\n"+b"\0"*4))
        raw = b"P5\n3 2\n255\n"+bytes([0,255,0,0,100,0])
        result = read_gray_crop(raw)
        _,dims,_,pixels = result.split(b"\n",3)
        self.assertEqual(dims,b"25 26")
        self.assertEqual(pixels[12*25+12],0)
        self.assertEqual(pixels[13*25+12],155)

    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg not present")
    def test_real_decoder_drops_clear_and_repeat_frames(self):
        calls=[]
        def ocr(image,lang):
            calls.append((image,lang))
            return "Synthetic Japanese %d"%len(calls)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp).resolve()
            cues=recognize_sup_prefix(fixture(),language="jpn",private_root=root,ocr=ocr)
            self.assertEqual(cues,(BitmapCue(1000,3000,"Synthetic Japanese 1"),
                                   BitmapCue(4000,6000,"Synthetic Japanese 2")))
            self.assertEqual(len(calls),2)
            self.assertTrue(all(l=="jpn" for _,l in calls))
            self.assertEqual(list(root.iterdir()),[])

    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg not present")
    def test_missing_ocr_text_does_not_create_cue(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(BitmapOCRUnavailable,"TEXT_EMPTY_OR_INVALID"):
                recognize_sup_prefix(fixture(),language="jpn",private_root=Path(tmp).resolve(),
                                     ocr=lambda *_:"")


if __name__ == "__main__":
    unittest.main()
