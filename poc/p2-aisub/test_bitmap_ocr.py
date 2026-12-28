"""Offline PGS acquisition tests, generated graphics only."""
import struct
import zlib
from types import SimpleNamespace
from unittest.mock import patch
import shutil
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "p2-sub-discovery"))
from owner_bitmap_ocr import (
    BitmapOCRUnavailable, BitmapCue, closed_prefix, read_gray_crop,
    recognize_sup_prefix, tesseract_text, unpack_display, indexed_sup_prefix,
    IndexedPGSTrack, pgs_track_compression,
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

    def test_vobsub_reports_actual_unsupported_codec_before_ocr(self):
        from test_embedded_smart_seek import fixture as mkv, elem, integer, H
        from owner_embedded_smart_seek import WarmRangeReader, SmartSeekUnavailable
        from owner_bitmap_ocr import capture_indexed_pgs, read_indexed_pgs
        def extra(n, codec, lang, *, enabled=1, forced=0):
            return elem(0xAE, integer(0xD7,n)+integer(0x83,17)+
                        elem(0x86,codec)+elem(0x22B59C,lang)+
                        integer(0xB9,enabled)+integer(0x55AA,forced))
        def reader(raw):
            size=65536
            return WarmRangeReader(size=len(raw),torrent_hash=H,torrent_size=len(raw),
                source_fingerprint="a"*64,direct_ranges=True,
                cache_fetch=lambda:{"Hash":H,"PiecesLength":size,"PiecesCount":1,"Pieces":{}},
                range_fetch=lambda lo,hi:raw[lo:hi+1])
        # Exact codec family, multiple declared languages. We do not choose
        # or infer one of these tracks, decode DVD packets or create text.
        raw=mkv(codec=b"S_VOBSUB",language=b"eng",extra_tracks=
                extra(4,b"S_VOBSUB",b"fre")+extra(5,b"S_VOBSUB",b"spa"))
        with tempfile.TemporaryDirectory() as folder, patch("owner_bitmap_ocr._local_ocr") as ocr:
            root=Path(folder).resolve()
            with self.assertRaisesRegex(SmartSeekUnavailable,"^SMART_SEEK_BITMAP_OCR_DVD_SUBTITLE_UNSUPPORTED$"):
                capture_indexed_pgs(reader(raw),root)
            ocr.assert_not_called()
            self.assertEqual(list(root.iterdir()),[])
        # Existing supported Japanese PGS wins even when other DVD tracks exist.
        raw=mkv(codec=b"S_HDMV/PGS",language=b"jpn",extra_tracks=extra(4,b"S_VOBSUB",b"eng"))
        selected=read_indexed_pgs(reader(raw))
        self.assertEqual(selected.index.track,7)
        self.assertEqual(selected.index.source_language,"ja")
        # An unsupported English-only PGS is not mistaken for a DVD subtitle.
        with self.assertRaisesRegex(BitmapOCRUnavailable,"^BITMAP_OCR_TRACK_UNVERIFIED$"):
            read_indexed_pgs(reader(mkv(codec=b"S_HDMV/PGS",language=b"eng")))
        # Forced/disabled VobSub does not masquerade as an eligible full track.
        raw=mkv(codec=b"S_HDMV/PGS",language=b"eng",extra_tracks=
                extra(4,b"S_VOBSUB",b"eng",enabled=0)+extra(5,b"S_VOBSUB",b"fre",forced=1))
        with self.assertRaisesRegex(BitmapOCRUnavailable,"^BITMAP_OCR_TRACK_UNVERIFIED$"):
            read_indexed_pgs(reader(raw))
        # Ambiguous Japan PGS remains unverified despite the DVD presence.
        raw=mkv(codec=b"S_HDMV/PGS",language=b"jpn",extra_tracks=
                extra(4,b"S_HDMV/PGS",b"jpn")+extra(5,b"S_VOBSUB",b"eng"))
        with self.assertRaisesRegex(BitmapOCRUnavailable,"^BITMAP_OCR_TRACK_UNVERIFIED$"):
            read_indexed_pgs(reader(raw))
        # Track identity collision takes precedence over any codec diagnostic.
        raw=mkv(codec=b"S_VOBSUB",language=b"eng",extra_tracks=extra(7,b"S_VOBSUB",b"fre"))
        with self.assertRaisesRegex(BitmapOCRUnavailable,"^BITMAP_OCR_TRACK_IDENTITY$"):
            read_indexed_pgs(reader(raw))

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
            closed_prefix(fixture(),max_cues=65)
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


    def test_zlib_and_clear_packets(self):
        def body(raw):
            result=b""
            pos=0
            while pos<len(raw):
                n=int.from_bytes(raw[pos+11:pos+13],"big")
                result+=raw[pos+10:pos+13+n]
                pos+=13+n
            return result
        visible=body(display(1000,1))
        clear=body(display(3000,2,visible=False))
        self.assertEqual(unpack_display(zlib.compress(visible),"zlib"),
                         unpack_display(visible,"none"))
        self.assertEqual(unpack_display(clear,"none")[1:],(True,False))
        for raw in (b"broken",zlib.compress(visible)+b"tail",
                    zlib.compress(b"x"*262145)):
            with self.assertRaisesRegex(BitmapOCRUnavailable,"ZLIB_INVALID"):
                unpack_display(raw,"zlib")
        with self.assertRaisesRegex(BitmapOCRUnavailable,"PACKET_TRUNCATED"):
            unpack_display(visible[:-1],"none")

    def test_indexed_visible_ordinals_exclude_clear_and_open_tail(self):
        rows=[]
        for ms,oid,visible in ((1000,1,True),(3000,2,False),(4000,3,True),
                               (6000,4,False),(7000,5,True)):
            sup=display(ms,oid,visible=visible)
            raw=b""
            pos=0
            while pos<len(sup):
                n=int.from_bytes(sup[pos+11:pos+13],"big")
                raw+=sup[pos+10:pos+13+n]
                pos+=13+n
            r,epoch,shown=unpack_display(zlib.compress(raw),"zlib")
            rows.append((ms*90,r,epoch,shown))
        track=IndexedPGSTrack(SimpleNamespace(points=tuple(range(5))),"zlib")
        with patch("owner_bitmap_ocr.read_indexed_display",side_effect=lambda r,t,o,c: rows[o]):
            raw,ordinals,spans=indexed_sup_prefix(object(),track,max_packets=5)
            self.assertEqual(ordinals,(0,2))
            self.assertEqual(spans,((90000,270000),(360000,540000)))
            raw2,ordinals2,spans2=indexed_sup_prefix(object(),track,start_ordinal=2,max_packets=3)
            self.assertEqual(ordinals2,(2,))
            self.assertEqual(spans2,(spans[1],))
        rows[2]=(rows[2][0],rows[2][1],False,True)
        with patch("owner_bitmap_ocr.read_indexed_display",side_effect=lambda r,t,o,c: rows[o]):
            with self.assertRaisesRegex(BitmapOCRUnavailable,"EPOCH_REQUIRED"):
                indexed_sup_prefix(object(),track,start_ordinal=2,max_packets=3)


    def test_pgs_checkpoint_clear_and_resume(self):
        from owner_embedded_smart_seek import EmbeddedIndex, save_capture, load_manual_capture, _pgs_fingerprint
        from owner_bitmap_ocr import capture_indexed_pgs
        fp="b"*64
        idx=EmbeddedIndex(fp,100000,1,1000000,1,99999,"c"*64,
                          tuple((1000+i*1000,0,i) for i in range(6)),"ja")
        track=IndexedPGSTrack(idx,"zlib")
        rows=[]
        for i in range(6):
            raw=display(1000+i*1000,i+1,visible=i%2==0)
            body=b""
            pos=0
            while pos<len(raw):
                n=int.from_bytes(raw[pos+11:pos+13],"big")
                body+=raw[pos+10:pos+13+n]
                pos+=13+n
            segs,epoch,visible=unpack_display(body,"none")
            rows.append(((1000+i*1000)*90,segs,epoch,visible))
        reader=SimpleNamespace(source_fingerprint=fp,size=100000)
        calls=[]
        def fake_recognize(raw,**kw):
            spans=closed_prefix(raw,max_cues=64)[1]
            calls.extend(kw["only_starts"])
            return tuple(BitmapCue(a//90,b//90,"日本語") for a,b in spans if a in kw["only_starts"])
        with tempfile.TemporaryDirectory() as tmp, \
             patch("owner_bitmap_ocr.read_indexed_pgs",return_value=track), \
             patch("owner_bitmap_ocr.read_indexed_display",side_effect=lambda r,t,o,c:rows[o]), \
             patch("owner_bitmap_ocr.recognize_sup_prefix",side_effect=fake_recognize), \
             patch("owner_bitmap_ocr.MAX_CUES",1):
            root=Path(tmp).resolve()
            first=capture_indexed_pgs(reader,root,ocr=lambda *_:"日本語")
            self.assertEqual(first.cleared,(1,))
            self.assertEqual(first.classified_count,2)
            self.assertFalse(first.index_complete)
            save_capture(root,first)
            prior=load_manual_capture(root,fp,100000,allow_pgs=True)
            self.assertEqual(prior.cues,first.cues)
            self.assertIsNone(load_manual_capture(root,fp,100000))
            second=capture_indexed_pgs(reader,root,prior=prior,ocr=lambda *_:"日本語")
            save_capture(root,second)
            final=capture_indexed_pgs(reader,root,prior=second,ocr=lambda *_:"日本語")
            save_capture(root,final)
            self.assertEqual(final.cleared,(1,3,5))
            self.assertEqual(tuple(c[0] for c in final.cues),(0,2,4))
            self.assertTrue(final.index_complete)
            self.assertEqual(len(calls),3)
            self.assertEqual(final.index.source_fingerprint,_pgs_fingerprint(fp))
            self.assertEqual(load_manual_capture(root,fp,100000,allow_pgs=True).cleared,final.cleared)


if __name__ == "__main__":
    unittest.main()
