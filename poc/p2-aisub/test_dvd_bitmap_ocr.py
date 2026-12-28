"""Offline DVD source contract. Authored graphics, no real media/provider."""
import hashlib
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
import zlib
from dataclasses import replace
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parent.parent/"p2-sub-discovery"))
import owner_embedded_smart_seek as s
import owner_dvd_bitmap_ocr as d
from owner_bitmap_ocr import BitmapOCRUnavailable
from test_embedded_smart_seek import elem,integer,H

PRIVATE=(b"# Synthetic VobSub\nsize: 1920x1080\norg: 0, 0\nscale: 100%, 100%\nalpha: 100%\n"
         b"smooth: OFF\nfadein/out: 0, 0\nalign: OFF at LEFT TOP\ntime offset: 0\nforced subs: OFF\n"
         b"palette: 000000, ffffff, cccccc, 999999, 3333fa, 1111bb, fa3333, bb1111, 33fa33, 11bb11, fafa33, bbbb11, fa33fa, bb11bb, 33fafa, 11bbbb\n"
         b"custom colors: OFF, tridx: 1000, colors: 000000, 444444, 888888, cccccc\n")

def packet(ticks=183, color=1):
    # 8x4 solid authored bitmap, not copyrighted pixels. 0001 = run
    # to end of line, color 1. Two lines per field.
    top=bytes((0,color))*2; bottom=top
    def u16(n):return n.to_bytes(2,"big")
    ctl=4+len(top)+len(bottom)
    coords=((20<<12)|27).to_bytes(3,"big")+((20<<12)|23).to_bytes(3,"big")
    ops=b"\x01\x03\x00\x10\x04\x00\xf0\x05"+coords+b"\x06"+u16(4)+u16(8)+b"\xff"
    stop=ctl+4+len(ops)
    controls=u16(0)+u16(stop)+ops+u16(ticks)+u16(stop)+b"\x02\xff"
    return u16(ctl+len(controls))+u16(ctl)+top+bottom+controls

def mkv(count=2,*,private=PRIVATE,language=None,bcp=None,compression=True,extra_english=False,
        duplicate=False,bad_duration=False,bad_zlib=False,changed_packet=False, simple=False):
    info=elem(0x1549A966,integer(0x2AD7B1,1000000))
    def track(n,lang,bcp=None):
        return elem(0xae,integer(0xd7,n)+integer(0x73c5,n)+integer(0x83,17)+integer(0x88,0)+
                    elem(0x86,b"S_VOBSUB")+(elem(0x22b59c,lang) if lang is not None else b"")+
                    (elem(0x22b59d,bcp) if bcp is not None else b"")+
                    elem(0x63a2,private)+(elem(0x6d80,elem(0x6240,elem(0x5034,b""))) if compression else b""))
    tracks=elem(0x1654AE6B,track(4,language,bcp)+track(4 if duplicate else 5,b"eng" if extra_english else b"fre")+track(6,b"spa"))
    def seek(at):
        return elem(0x114D9B74,elem(0x4DBB,elem(0x53AB,bytes.fromhex("1c53bb6b"))+integer(0x53AC,at)))
    at=len(seek(0)+info+tracks);clusters=[];points=[]
    for ordinal in range(count):
        start=88505+ordinal*4000
        stamp=integer(0xe7,start)
        raw=packet(color=2 if changed_packet and ordinal==0 else 1)
        body=zlib.compress(raw) if compression else raw
        if bad_zlib and ordinal==0:body+=b"trailing"
        payload=b"\x84\0\0\0"+body
        block=(elem(0xa3,payload) if simple else elem(0xa0,elem(0xa1,payload)+integer(0x9b,2084 if bad_duration else 2082)))
        cluster=elem(0x1F43B675,stamp+block)
        points.append(elem(0xbb,integer(0xb3,start)+elem(0xb7,integer(0xf7,4)+integer(0xf1,at)+integer(0xf0,len(stamp)))))
        clusters.append(cluster);at+=len(cluster)
    return elem(0x1A45DFA3,b"")+elem(0x18538067,seek(at)+info+tracks+b"".join(clusters)+elem(0x1c53bb6b,b"".join(points)))

def reader(raw, fp="a"*64):
    return s.WarmRangeReader(size=len(raw),torrent_hash=H,torrent_size=len(raw),
        source_fingerprint=fp,direct_ranges=True,
        cache_fetch=lambda:{"Hash":H,"PiecesLength":65536,"PiecesCount":1,"Pieces":{}},
        range_fetch=lambda lo,hi:raw[lo:hi+1])

class DVDTests(unittest.TestCase):
    def test_actual_metadata_conventions_and_exact_language(self):
        idx,private,canvas,compression=d.read_indexed_dvd(reader(mkv()))
        self.assertEqual((idx.track,idx.source_language,canvas,compression),(4,"en",(1920,1080),"zlib"))
        self.assertEqual(private,PRIVATE)
        self.assertEqual(d.read_indexed_dvd(reader(mkv(language=b"eng")))[0].track,4)
        self.assertEqual(d.read_indexed_dvd(reader(mkv(language=b"fre",bcp=b"en-US")))[0].track,4)
        for kw in ({"language":b"und"},{"language":b"eng","bcp":b"und"},{"language":b"fre"},
                   {"extra_english":True},{"duplicate":True}):
            with self.subTest(kw=kw),self.assertRaises(BitmapOCRUnavailable):
                d.read_indexed_dvd(reader(mkv(**kw)))

    def test_private_and_spu_guards(self):
        self.assertEqual(d.private_canvas(PRIVATE),(1920,1080))
        self.assertEqual(d.spu_timing(packet(),(1920,1080)),2082)
        for value in (PRIVATE.replace(b"time offset: 0",b"time offset: 100"),
                      PRIVATE.replace(b"custom colors: OFF",b"custom colors: ON"),
                      PRIVATE+b"file: malicious.sub\n",
                      PRIVATE+b"size: 1920x1080\n"):
            with self.assertRaises(BitmapOCRUnavailable):
                d.private_canvas(value)
        for raw in (packet()[:-1],packet()[:-2]+b"\x01\xff",packet()[:2]+b"\0\0"+packet()[4:]):
            with self.assertRaises(BitmapOCRUnavailable):
                d.spu_timing(raw,(1920,1080))

    def test_oversized_decimal_rejected_before_ocr(self):
        private=PRIVATE.replace(b"1920x1080",b"9"*5000+b"x1080")
        with self.assertRaisesRegex(BitmapOCRUnavailable,"DVD_PRIVATE_PALETTE_OR_CANVAS"):
            d.private_canvas(private)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize") as ocr:
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"DVD_PRIVATE_PALETTE_OR_CANVAS"):
                d.capture_indexed_dvd(reader(mkv(private=private)),Path(tmp).resolve())
            ocr.assert_not_called()

    def test_compressed_duration_and_resume_rejections_before_ocr(self):
        for kw in ({"bad_duration":True},{"bad_zlib":True}):
            with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=lambda p,rows,r,**kw:tuple((a,a+b,"Synthetic EN") for a,b,_ in rows)):
                if "bad_duration" in kw: # all points invalid: no fake text
                    with self.assertRaisesRegex(s.SmartSeekUnavailable,"SMART_SEEK_WAIT_CACHE"):
                        d.capture_indexed_dvd(reader(mkv(**kw)),Path(tmp).resolve())
                else:
                    partial=d.capture_indexed_dvd(reader(mkv(**kw)),Path(tmp).resolve())
                    self.assertEqual(tuple(o for o,*_ in partial.cues),(1,))
                    self.assertFalse(partial.index_complete)
        raw=mkv(); calls=[]
        def recognize(private,rows,root,**_):
            calls.extend(rows)
            return tuple((start,start+dur,"Synthetic EN") for start,dur,_ in rows)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=recognize):
            root=Path(tmp).resolve()
            first=d.capture_indexed_dvd(reader(raw),root,max_cues=1)
            s.save_capture(root,first)
            prior=s.load_manual_capture(root,"a"*64,len(raw),allow_pgs=True)
            self.assertEqual(len(calls),1)
            self.assertIsNone(s.load_manual_capture(root,"a"*64,len(raw)))
            bad=replace(prior,dvd_packet_hashes=("b"*64,))
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"DVD_RESUME_PACKET_CHANGED"):
                d.capture_indexed_dvd(reader(raw,prior.index.source_fingerprint),root,prior=bad)
            bad=replace(prior,index=replace(prior.index,dvd_codecprivate_sha256="c"*64))
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"DVD_RESUME_INDEX_CHANGED"):
                d.capture_indexed_dvd(reader(raw,prior.index.source_fingerprint),root,prior=bad)
            final=d.capture_indexed_dvd(reader(raw,prior.index.source_fingerprint),root,prior=prior,max_cues=1)
            s.save_capture(root,final)
            self.assertEqual(final.cues[:1],first.cues)
            self.assertEqual(len(calls),2)
            self.assertTrue(final.index_complete)
            self.assertEqual(s.load_manual_capture(root,"a"*64,len(raw),allow_pgs=True).dvd_packet_hashes,final.dvd_packet_hashes)
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"CHECKPOINT_CONFLICT"):
                s.save_capture(root,replace(final,dvd_packet_hashes=("b"*64,*final.dvd_packet_hashes[1:])))
            payload=(s._checkpoint_dir(root,final.index.source_fingerprint)/"capture-00002.json").read_text()
            self.assertIn("TTV-EMBEDDED-DVD-CAPTURE-V1",payload)

    def test_sparse_cue_local_deferral_backfill_and_hash_custody(self):
        raw=mkv(8); original=d.indexed_packet
        def recognize(private,rows,root,**_):
            return tuple((a,a+dur,"Synthetic EN") for a,dur,_ in rows)
        def damaged(rd,idx,ordinal,canvas,clusters):
            if ordinal==2: raise s.SmartSeekUnavailable("SMART_SEEK_ELEMENT_SIZE_UNSUPPORTED")
            if ordinal==3: raise s.SmartSeekUnavailable("TRUNCATED_EBML")
            return original(rd,idx,ordinal,canvas,clusters)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=recognize):
            root=Path(tmp).resolve()
            with patch("owner_dvd_bitmap_ocr.indexed_packet",side_effect=damaged):
                first=d.capture_indexed_dvd(reader(raw),root,max_cues=8)
            self.assertEqual(tuple(o for o,*_ in first.cues),(0,1,4,5,6,7))
            self.assertEqual(first.range_reason,"SMART_SEEK_WAIT_CACHE")
            self.assertFalse(first.index_complete)
            s.save_capture(root,first)
            prior=s.load_manual_capture(root,"a"*64,len(raw),allow_pgs=True)
            final=d.capture_indexed_dvd(reader(raw,prior.index.source_fingerprint),root,prior=prior,max_cues=8)
            self.assertTrue(final.index_complete)
            self.assertEqual(tuple(o for o,*_ in final.cues),tuple(range(8)))
            self.assertEqual([final.dvd_packet_hashes[o] for o in (0,1,4,5,6,7)],list(first.dvd_packet_hashes))
            s.save_capture(root,final)
            self.assertEqual(s.load_manual_capture(root,"a"*64,len(raw),allow_pgs=True).cues,final.cues)
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"CHECKPOINT_CONFLICT"):
                s.save_capture(root,replace(final,dvd_packet_hashes=("b"*64,*final.dvd_packet_hashes[1:])))

    def test_isolate_bitmap_cue_errors_and_prioritize_signed_playhead_hint(self):
        raw=mkv(60); original=d.indexed_packet
        def recognize(private,rows,root,**_):
            return tuple((a,a+dur,"Synthetic EN") for a,dur,_ in rows)
        def corrupt(rd,idx,ordinal,canvas,clusters):
            if ordinal in (1,2): d.fail("DVD_BLOCK_TYPE")
            return original(rd,idx,ordinal,canvas,clusters)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=recognize):
            root=Path(tmp).resolve()
            with patch("owner_dvd_bitmap_ocr.indexed_packet",side_effect=corrupt):
                first=d.capture_indexed_dvd(reader(raw),root,max_cues=4)
                self.assertEqual(tuple(o for o,*_ in first.cues),(0,3))
                resumed=d.capture_indexed_dvd(reader(raw,first.index.source_fingerprint),root,prior=first,max_cues=8,playback_position=88505+4000*30)
            self.assertEqual(resumed.new_cues,8)
            self.assertTrue(all(28<=o<=35 for o,*_ in resumed.cues if o not in (0,3)))
            self.assertFalse(resumed.index_complete)
            s.save_capture(root,first);s.save_capture(root,resumed)
            self.assertEqual(s.load_manual_capture(root,"a"*64,len(raw),allow_pgs=True).cues,resumed.cues)
            with patch("owner_dvd_bitmap_ocr.indexed_packet",side_effect=BitmapOCRUnavailable("BITMAP_OCR_DVD_INDEX_IDENTITY")):
                with self.assertRaisesRegex(s.SmartSeekUnavailable,"DVD_INDEX_IDENTITY"):
                    d.capture_indexed_dvd(reader(raw),root)

    def test_bad_image_isolation_keeps_valid_displays_and_runtime_failure(self):
        raw=mkv(3)
        def recognize(private,rows,root,**_):
            if len(rows)>1 or rows[0][0]==92505:
                d.fail("TEXT_EMPTY_OR_INVALID")
            return tuple((a,a+b,"Synthetic EN") for a,b,_ in rows)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=recognize):
            result=d.capture_indexed_dvd(reader(raw),Path(tmp).resolve())
            self.assertEqual(tuple(o for o,*_ in result.cues),(0,2))
            self.assertFalse(result.index_complete)
            self.assertEqual(result.range_reason,"SMART_SEEK_WAIT_CACHE")
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=BitmapOCRUnavailable("BITMAP_OCR_DVD_OCR_RUNTIME_UNAVAILABLE")):
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"DVD_OCR_RUNTIME_UNAVAILABLE"):
                d.capture_indexed_dvd(reader(raw),Path(tmp).resolve())

    def test_muxer_one_ms_ceiling_not_general_mismatch(self):
        raw=mkv(); self.assertIn(integer(0x9b,2082),raw)
        rounded=raw.replace(integer(0x9b,2082),integer(0x9b,2083))
        with tempfile.TemporaryDirectory() as tmp, patch("owner_dvd_bitmap_ocr.recognize",side_effect=lambda p,rows,r,**kw:tuple((a,a+b,"Synthetic EN") for a,b,_ in rows)):
            result=d.capture_indexed_dvd(reader(rounded),Path(tmp).resolve())
            self.assertTrue(result.index_complete)
            self.assertEqual([b-a for _,a,b,_ in result.cues],[2082,2082])

    @unittest.skipUnless(shutil.which("ffmpeg"),"FFmpeg not present")
    def test_actual_ffmpeg_decoder_and_english_handoff(self):
        raw=mkv(simple=True);calls=[]
        def ocr(image,lang):
            calls.append(lang)
            self.assertTrue(image.startswith(b"P5\n"))
            return "Synthetic EN"
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp).resolve()
            saved=d.capture_indexed_dvd(reader(raw),root,ocr=ocr)
            self.assertEqual(saved.cues,((0,88505,90587,"Synthetic EN"),(1,92505,94587,"Synthetic EN")))
            self.assertEqual(calls,["eng","eng"])
            self.assertEqual(list(root.iterdir()),[])
            # Adjacent explicit stop/start is a visible transition; decoder
            # may emit previous hold at boundary-1us rather than blank.
            cues=d.recognize(PRIVATE,[(1000,2082,packet()),(3082,2082,packet())],root,ocr=ocr)
            self.assertEqual([(a,b) for a,b,_ in cues],[(1000,3082),(3082,5164)])

    def test_manual_route_only_and_capture_limit(self):
        from owner_selected_file_resolver import TorrServerSelectedFile
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from matcher import Media
        raw=mkv(10); doc={"hash":H,"torrent_size":len(raw),"file_stats":[{"id":1,"path":"Synthetic.mkv","length":len(raw)}]}
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,"Pieces":{"0":{"Id":0,"Completed":True}},"Torrent":doc}
        media=Media("test-profile",H,1,"Synthetic.mkv")
        selected=TorrServerSelectedFile(1,"Synthetic.mkv",len(raw))
        cfg=OwnerLocalTorrServer("test-profile",8090)
        def post(base,path,body,cap):return doc if path=="/torrents" else cache
        def fetch(base,h,i,size,lo,hi):return raw[lo:hi+1]
        def recognize(private,rows,root,**_):
            return tuple((start,start+dur,"Synthetic EN") for start,dur,_ in rows)
        with tempfile.TemporaryDirectory() as tmp, patch("owner_embedded_smart_seek._post",side_effect=post), patch("owner_embedded_smart_seek._range",side_effect=fetch),patch("owner_dvd_bitmap_ocr.recognize",side_effect=recognize) as recog:
            root=Path(tmp).resolve()
            with self.assertRaisesRegex(s.SmartSeekUnavailable,"EN_TEXT_TRACK_NOT_FOUND"):
                s.selected_capture(cfg,media,selected,private_root=root,direct_ranges=True,multilingual=True)
            recog.assert_not_called()
            saved=s.selected_capture(cfg,media,selected,private_root=root,direct_ranges=True,multilingual=True,allow_pgs=True,manual_text_index=True)
            self.assertEqual(len(saved.cues),8)
            self.assertFalse(saved.index_complete)
            self.assertEqual(saved.index.bitmap_compression,"dvd-zlib")
            self.assertEqual(saved.index.source_language,"en")
            self.assertEqual(recog.call_count,1)
if __name__=="__main__":unittest.main()
