"""EF-R05B new pure offline reader boundaries. No real torrent or provider."""
from pathlib import Path
import sys
import unittest
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "p2-sub-discovery"))
from owner_embedded_smart_seek import (
    SmartSeekUnavailable, WarmRangeReader, selected_file_layout, capture,
    EmbeddedCapture, load_capture, save_capture,
)

H = "a" * 40


def elem(tag, body):
    ident = tag.to_bytes((tag.bit_length() + 7) // 8, "big")
    width = next(w for w in range(1, 9) if len(body) < (1 << (7*w)) - 1)
    return ident + ((1 << (7*width)) | len(body)).to_bytes(width, "big") + body


def integer(tag, n, width=4):
    return elem(tag, n.to_bytes(width, "big"))


def fixture(count=3, language=b"eng", *, tracks_padding=0, cues_padding=0, codec=b"S_TEXT/UTF8", extra_tracks=b""):
    info = elem(0x1549A966, integer(0x2AD7B1, 1000000))
    track = elem(0xAE, integer(0xD7, 7) + integer(0x83, 17)
                 + elem(0x86, codec) + elem(0x22B59C, language))
    tracks = elem(0x1654AE6B, track + extra_tracks + (elem(0xEC, b"\0" * tracks_padding) if tracks_padding else b""))
    def seek(at):
        return elem(0x114D9B74, elem(0x4DBB, elem(0x53AB, bytes.fromhex("1c53bb6b"))
                                      + integer(0x53AC, at)))
    clusters = []
    times = []
    for i in range(count):
        ct = i * 2000
        stamp = integer(0xE7, ct)
        block = elem(0xA1, b"\x87\x00\x00\x00" + ("Synthetic EN "+str(i)).encode())
        clusters.append(elem(0x1F43B675, stamp + elem(0xA0, block + integer(0x9B, 1000))))
        times.append((ct, len(stamp)))
    prefix = seek(0) + info + tracks
    offsets = []
    at = len(prefix)
    for cluster in clusters:
        offsets.append(at)
        at += len(cluster)
    index = elem(0x1C53BB6B, b"".join(
        elem(0xBB, integer(0xB3, ct) + elem(0xB7, integer(0xF7, 7)
                                          + integer(0xF1, co) + integer(0xF0, rel)))
        for (ct, rel), co in zip(times, offsets)) + (elem(0xEC, b"\0" * cues_padding) if cues_padding else b""))
    return elem(0x1A45DFA3, b"") + elem(0x18538067, seek(at) + info + tracks + b"".join(clusters) + index)


class EmbeddedSmartSeekTests(unittest.TestCase):

    def test_explicit_embedded_accepts_large_index_on_exact_selected_main_file(self):
        import hashlib
        from owner_embedded_smart_seek import read_index
        raw = fixture(tracks_padding=300_000, cues_padding=2 * 1024 * 1024)
        files = [{"id": i, "path": f"extras/{i}.mkv", "length": 100} for i in range(1, 12)]
        files.append({"id": 12, "path": "movie/Main.mkv", "length": len(raw)})
        doc = {"hash": H, "file_stats": files, "torrent_size": len(raw) + 1100}
        self.assertEqual(selected_file_layout(doc, H, 12, "movie/Main.mkv", len(raw)), len(raw) + 1100)
        with self.assertRaisesRegex(SmartSeekUnavailable, "MEDIA_CHANGED"):
            selected_file_layout(doc, H, 11, "movie/Main.mkv", len(raw))

        def reader(direct):
            fetches = []
            def read(lo, hi):
                fetches.append((lo, hi))
                return raw[lo:hi+1]
            size = 65536
            count = (doc["torrent_size"] + size - 1) // size
            r = WarmRangeReader(size=len(raw), torrent_hash=H, torrent_size=doc["torrent_size"],
                source_fingerprint=hashlib.sha256(b"exact-main-file").hexdigest(),
                direct_ranges=direct, cache_fetch=lambda: {
                    "Hash": H, "PiecesLength": size, "PiecesCount": count,
                    "Pieces": {str(i): True for i in range(count)}}, range_fetch=read)
            return r, fetches
        r, fetches = reader(True)
        index = read_index(r, multilingual=True, manual_text_index=True)
        self.assertEqual(index.track, 7)
        self.assertEqual([p[0] for p in index.points], [0, 2000, 4000])
        self.assertTrue(all(0 <= lo <= hi < len(raw) for lo, hi in fetches))
        for direct in (False, True):
            r, _ = reader(direct)
            with self.assertRaises(SmartSeekUnavailable):
                read_index(r, multilingual=True)

    def test_explicit_embedded_large_index_still_has_a_ceiling(self):
        from owner_embedded_smart_seek import read_index
        raw = fixture(tracks_padding=1024 * 1024)
        def read(lo, hi):
            return raw[lo:hi + 1]
        size = 65536
        count = (len(raw) + size - 1) // size
        r = WarmRangeReader(size=len(raw), torrent_hash=H, source_fingerprint="a" * 64,
            direct_ranges=True, cache_fetch=lambda: {"Hash": H, "PiecesLength": size,
            "PiecesCount": count, "Pieces": {}}, range_fetch=read)
        with self.assertRaisesRegex(SmartSeekUnavailable, "PAYLOAD_UNSUPPORTED"):
            read_index(r, multilingual=True, manual_text_index=True)
        self.assertLess(r.bytes, 1024 * 1024)

    def test_ah02_ah03_signed_playback_v3_and_v2_compatibility(self):
        import json
        from types import SimpleNamespace
        from p3_redmi_current_state import (SignedRedmiStateCache, RedmiStateRejected,
            sign_synthetic_state, mac_body)
        from p3_owner_current_redmi import OwnerCurrentRedmiReader
        key = b"k"*32
        now = 1234567890000
        cache = SignedRedmiStateCache(key)
        def wire(seq, playback=None, choice="EMBEDDED_REQUESTED", active=True):
            return sign_synthetic_state(key, boot_id="a"*32, sequence=seq,
                kind="PLAY_REQUEST_ACCEPTED", tv_session_id="b"*32,
                torrent_hash="c"*40, file_index=1, active=active,
                subtitle_choice=choice, sent_at_ms=now, nonce=f"{seq:032x}",
                media_key="media."+"d"*64, playback=playback)
        v2 = cache.receive(wire(1), now_ms=now, monotonic_s=100)
        self.assertIsNone(v2.playback)
        raw = wire(2, (42000, True, False, 1200))
        parts = mac_body(json.loads(raw)).decode("ascii").splitlines()
        self.assertEqual(parts[-4:], ["42000", "1", "0", "1200"])
        tampered = json.loads(raw)
        tampered["position_ms"] = 43000
        with self.assertRaisesRegex(RedmiStateRejected, "AUTH_FAILED"):
            cache.receive(json.dumps(tampered).encode(), now_ms=now, monotonic_s=101)
        v3 = cache.receive(raw, now_ms=now+100, monotonic_s=101)
        self.assertEqual(v3.playback.position_ms, 42000)
        self.assertTrue(v3.playback.playing)
        self.assertFalse(v3.playback.buffering)
        self.assertEqual(v3.playback.sample_age_ms, 1200)
        self.assertEqual(v3.playback.received_monotonic, 101)
        self.assertEqual(v3.playback.send_wall_delta_ms, 100)
        from unittest.mock import Mock
        from owner_selected_file_resolver import TorrServerSelectedFile
        reader = object.__new__(OwnerCurrentRedmiReader)
        selected = TorrServerSelectedFile(1, "Synthetic.mkv", 10000)
        reader._ts = Mock(return_value=selected)
        reader._ts.profile_id = "owner"
        reader._cache = SimpleNamespace(read_fresh=lambda: cache.read_fresh(monotonic_s=102))
        reader._owner, reader._rights, reader._vi = lambda: True, lambda *_: True, lambda *_: "ABSENT"
        reader._selected_file_inspector = None
        current = reader.read_v3()
        reader._ts.assert_called_once_with("owner", "c"*40, 1)
        self.assertIs(current.selected_file, selected)
        self.assertEqual(current.playback, v3.playback)
        self.assertEqual(current.source_mode, "embedded")
        self.assertEqual(current.tv_session_id, "b"*32)
        with self.assertRaises(RedmiStateRejected):
            cache.receive(raw, now_ms=now, monotonic_s=102)
        for bad in [(-1, True, False, 0), (1, True, False, 2001),
                    (1, 1, False, 0), (True, True, False, 0)]:
            with self.assertRaisesRegex(RedmiStateRejected, "PLAYBACK_INVALID"):
                cache.receive(wire(3, bad), now_ms=now, monotonic_s=102)
        paused = cache.receive(wire(3, (42000, False, True, 0), "F3_ON"),
                               now_ms=now, monotonic_s=102)
        self.assertFalse(paused.playback.playing)
        self.assertTrue(paused.playback.buffering)
        self.assertEqual(reader.read_v3().source_mode, "f3")
        with self.assertRaisesRegex(RedmiStateRejected, "STALE"):
            cache.read_fresh(monotonic_s=111)
        # V2 immediate intent must clear, not restamp, the previous observation.
        self.assertIsNone(cache.receive(wire(4), now_ms=now, monotonic_s=103).playback)
        with self.assertRaisesRegex(RedmiStateRejected, "PLAYBACK_INVALID"):
            cache.receive(wire(5, (1, True, False, 0), "OFF", False),
                          now_ms=now, monotonic_s=104)
        cache.receive(wire(5, choice="OFF", active=False), now_ms=now, monotonic_s=104)
        with self.assertRaisesRegex(RedmiStateRejected, "OFF_OR_INACTIVE"):
            cache.read_fresh(monotonic_s=105)

    def test_ah04_advancing_sample_rejects_discontinuity_and_scope(self):
        from p3_redmi_current_state import SignedRedmiStateCache, sign_synthetic_state, RedmiStateRejected
        key = b"k"*32
        def scenario(second, *, sequence=2, second_mode="EMBEDDED_ON",
                     session="b"*32, interval=3):
            cache = SignedRedmiStateCache(key)
            def wire(seq, sample, choice, sid, time):
                return sign_synthetic_state(key, boot_id="a"*32, sequence=seq,
                    kind="PLAY_REQUEST_ACCEPTED", tv_session_id=sid,
                    torrent_hash="c"*40, file_index=1, active=True,
                    subtitle_choice=choice, sent_at_ms=time, nonce=f"{seq:032x}",
                    media_key="media."+"d"*64, playback=sample)
            clock=1234567890000
            cache.receive(wire(1,(100000,True,False,0),"EMBEDDED_ON","b"*32,clock),
                          now_ms=clock,monotonic_s=100)
            sent=clock+3000
            cache.receive(wire(sequence,second,second_mode,session,sent),
                          now_ms=sent,monotonic_s=100+interval)
            return cache
        good=scenario((103000,True,False,0))
        state,age=good.read_advancing(monotonic_s=104)
        self.assertEqual(state.playback.position_ms,103000)
        self.assertEqual(age,16000)
        for label,opts in (
            ("seek",{"second":(300000,True,False,0)}),
            ("pause",{"second":(103000,False,False,0)}),
            ("buffer",{"second":(103000,True,True,0)}),
            ("v2",{"second":None}),
            ("rate",{"second":(106000,True,False,0)}),
            ("gap",{"second":(103000,True,False,0),"sequence":3}),
            ("session",{"second":(103000,True,False,0),"session":"e"*32}),
            ("mode",{"second":(103000,True,False,0),"second_mode":"F3_ON"}),
            ("transit_jitter",{"second":(103000,True,False,0),"interval":5}),
        ):
            with self.subTest(label=label):
                self.assertIsNone(scenario(**opts).read_advancing(monotonic_s=106))
        with self.assertRaisesRegex(RedmiStateRejected,"STALE"):
            good.read_advancing(monotonic_s=112)

    def test_multilingual_selection_and_legacy_en_only(self):
        from owner_embedded_smart_seek import _select_track, _track
        def track(n, lang, kind=17, original=0):
            return elem(0xAE, integer(0xD7,n) + integer(0x83,kind)
                        + elem(0x86,b"S_TEXT/UTF8") + elem(0x22B59D,lang)
                        + integer(0x55AE,original))
        for raw, canonical in ((b"jpn","ja"), (b"ko-KR","ko"), (b"tha","th"),
                               (b"chi","zh"), (b"zh-Hans","zh-Hans"),
                               (b"zh-TW","zh-Hant"), (b"fra","fr"), (b"rus","ru"),
                               (b"deu","de"), (b"spa","es"), (b"ara","ar"), (b"fil","fil")):
            with self.subTest(raw=raw):
                self.assertEqual(_select_track(track(7,raw), multilingual=True),(7,canonical))
                self.assertEqual(_select_track(track(7,raw)+track(8,b"eng"), multilingual=True),(8,"en"))
                with self.assertRaisesRegex(SmartSeekUnavailable,"EN_TEXT_TRACK_NOT_FOUND"):
                    _track(track(7,raw))
        self.assertEqual(_select_track(track(7,b"jpn")+track(8,b"kor")+
                         track(9,b"kor",kind=2,original=1), multilingual=True),(8,"ko"))
        self.assertEqual(_select_track(track(7,b"und")+track(8,b"jpn"),multilingual=True),(8,"ja"))
        self.assertEqual(_select_track(track(7,b"und"),multilingual=True),(7,"und"))
        self.assertEqual(_select_track(track(7,b"mul"),multilingual=True),(7,"und"))
        self.assertEqual(_select_track(track(7,b"eng")+track(8,b"eng"),multilingual=True),(7,"en"))
        self.assertEqual(_select_track(track(7,b"vie")+track(8,b"fra"),multilingual=True),(8,"fr"))
        with self.assertRaisesRegex(SmartSeekUnavailable,"EN_TEXT_TRACK_NOT_FOUND"):
            _select_track(track(7,b"vie"),multilingual=True)

    def test_multilingual_capture_checkpoint_isolated_and_segment_language(self):
        from owner_embedded_smart_seek import load_manual_capture, _segment_handoff
        blob=fixture(language=b"fra")
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,"Pieces":{}}
        def rd(fp):
            return WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint=fp,
                cache_fetch=lambda:cache,range_fetch=lambda lo,hi:blob[lo:hi+1],direct_ranges=True)
        first=capture(rd("b"*64),max_new=1,multilingual=True)
        self.assertEqual(first.index.source_language,"fr")
        self.assertNotEqual(first.index.source_fingerprint,"b"*64)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            save_capture(root,first)
            self.assertIsNone(load_capture(root,"b"*64,len(blob)))
            prior=load_manual_capture(root,"b"*64,len(blob))
            self.assertEqual(prior.index,first.index)
            final=capture(rd(prior.index.source_fingerprint),prior=prior,multilingual=True)
            save_capture(root,final)
            self.assertEqual(len(final.cues),3)
            found={n:(a,b,text) for n,a,b,text in final.cues}
            handoff=_segment_handoff(final.index,found,(0,))
            self.assertEqual(handoff.source_language,"fr")
            self.assertEqual(load_manual_capture(root,"b"*64,len(blob)).cues,final.cues)

    def test_regular_en_beats_named_sdh_even_if_sdh_default(self):
        from owner_embedded_smart_seek import _track
        def track(n, name, default=1, hearing=0, lang=b"eng"):
            return elem(0xAE, integer(0xD7,n) + integer(0x83,17)
                        + elem(0x86,b"S_TEXT/UTF8") + elem(0x22B59C,lang)
                        + elem(0x536E,name) + integer(0x88,default)
                        + integer(0x55AB,hearing))
        self.assertEqual(_track(track(7,b"English (SDH)") +
                                track(8,b"English",0) + track(9,b"French",lang=b"fra")),8)
        self.assertEqual(_track(track(7,b"English",hearing=1)+track(8,b"English",0)),8)
        self.assertEqual(_track(track(7,b"English SDH")),7)
        self.assertEqual(_track(track(7,b"English_SDH")+track(8,b"English",0)),8)
        with self.assertRaisesRegex(SmartSeekUnavailable,"EN_TRACK_AMBIGUOUS"):
            _track(track(7,b"English")+track(8,b"English"))

    def test_regular_en_beats_default_sdh_ffprobe_and_companion_files(self):
        import json
        from owner_torrserver_embedded_en import _english_text_track, EmbeddedEnglishUnavailable
        from owner_torrserver_subs import OwnerTorrServerSubtitleReader
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from matcher import Media

        def probe(index, title, default=0, hi=0):
            return {"index": index, "codec_type": "subtitle", "codec_name": "subrip",
                    "tags": {"language": "eng", "title": title},
                    "disposition": {"default": default, "hearing_impaired": hi}}

        def select(*tracks):
            return _english_text_track(json.dumps({"streams": tracks}).encode())

        self.assertEqual(select(probe(7, "English_SDH", 1), probe(8, "English")), 8)
        self.assertEqual(select(probe(7, "English", 1, 1), probe(8, "English")), 8)
        self.assertEqual(select(probe(7, "English (SDH)", 1)), 7)
        with self.assertRaisesRegex(EmbeddedEnglishUnavailable, "TRACK_AMBIGUOUS"):
            select(probe(7, "English"), probe(8, "English"))

        rows = [{"index": 7, "name": "movie.eng.SDH.srt", "format": "srt"},
                {"index": 8, "name": "movie.eng.srt", "format": "srt"}]
        config = OwnerLocalTorrServer("test", 8090)
        media = Media("test", H, 0, "movie.mkv")
        reader = OwnerTorrServerSubtitleReader(
            config, transport=lambda *_: json.dumps(rows).encode())
        self.assertEqual(reader.list_for_media(media).en.index, 8)
        rows.pop()
        self.assertEqual(reader.list_for_media(media).en.index, 7)

    def test_f3_en_inventory_distinguishes_absent_from_unusable(self):
        import json
        from owner_torrserver_ffp_tracks import _embedded_track_state, _vi_embedded_track_state
        video = {"codec_type": "video"}
        audio = {"codec_type": "audio"}
        def sub(lang, codec="subrip"):
            return {"codec_type": "subtitle", "codec_name": codec, "tags": {"language": lang}}
        def raw(*streams):
            return json.dumps({"streams": streams}).encode()
        def en(*streams):
            return _embedded_track_state(raw(*streams), english=True)
        self.assertEqual(en(video, audio), "ABSENT")
        self.assertEqual(en(video, sub("vie"), sub("fra")), "ABSENT")
        self.assertEqual(en(video, sub("eng", "hdmv_pgs_subtitle")), "PRESENT")
        self.assertEqual(en(video, sub("en-US"), sub("eng")), "PRESENT")
        self.assertEqual(en(video, sub("und")), "UNKNOWN")
        self.assertEqual(en(video, {"codec_type": "subtitle"}), "UNKNOWN")
        self.assertEqual(en(audio), "UNKNOWN")
        def multi(*streams):
            return _embedded_track_state(raw(*streams), english=True, multilingual=True)
        self.assertEqual(multi(video, sub("fra")), "PRESENT")
        self.assertEqual(multi(video, sub("und")), "PRESENT")
        self.assertEqual(multi(video, sub("vie")), "ABSENT")
        self.assertEqual(multi(video, sub("fra", "hdmv_pgs_subtitle")), "ABSENT")
        self.assertEqual(multi(video, audio), "ABSENT")
        self.assertEqual(_embedded_track_state(b"bad", english=True), "UNKNOWN")
        # Preserve the old VI inventory policy.
        self.assertEqual(_vi_embedded_track_state(raw(video, sub("eng"))), "ABSENT")
        self.assertEqual(_vi_embedded_track_state(raw(video, sub("vie"))), "PRESENT")
        self.assertEqual(_vi_embedded_track_state(raw(video, sub("und"))), "UNKNOWN")

    def test_range_transport_classification(self):
        from unittest.mock import patch
        from urllib.error import HTTPError, URLError
        from owner_embedded_smart_seek import _range, is_range_transient
        for exc, code in [
            (TimeoutError(), "SMART_SEEK_RANGE_TIMEOUT"),
            (URLError(TimeoutError()), "SMART_SEEK_RANGE_TIMEOUT"),
            (URLError(ConnectionRefusedError()), "SMART_SEEK_RANGE_CONNECT"),
            (HTTPError("http://localhost",503,"",{},None), "SMART_SEEK_RANGE_HTTP_503"),
            (OSError(), "SMART_SEEK_RANGE_IO")]:
            with patch("owner_embedded_smart_seek._opener") as opener:
                opener.return_value.open.side_effect=exc
                with self.assertRaisesRegex(SmartSeekUnavailable,code):
                    _range("http://localhost",H,1,65536,0,65535)
            self.assertTrue(is_range_transient(code))
        self.assertFalse(is_range_transient("SMART_SEEK_RANGE_MISMATCH"))

    def test_direct_transient_window_is_attempted_once_per_step(self):
        calls=[]
        p=65536
        cache={"Hash":H,"PiecesLength":p,"PiecesCount":2,"Pieces":{}}
        def fetch(lo,hi):
            calls.append(lo)
            if lo==0:raise SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT")
            return b"x"*(hi-lo+1)
        rd=WarmRangeReader(size=2*p,torrent_hash=H,source_fingerprint="b"*64,
            cache_fetch=lambda:cache,range_fetch=fetch,direct_ranges=True)
        for at in (0,10):
            with self.assertRaisesRegex(SmartSeekUnavailable,"RANGE_TIMEOUT"):
                rd.get(at,1)
        self.assertEqual(rd.get(p,1),b"x")
        self.assertEqual(calls,[0,p])
        self.assertEqual((rd.requests,rd.bytes),(2,2*p))

    def test_direct_skips_failed_cue_and_resumes_immutable_gap(self):
        from unittest.mock import patch
        blob=fixture()
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,"Pieces":{}}
        def rd():
            return WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,
                cache_fetch=lambda:cache,range_fetch=lambda lo,hi:blob[lo:hi+1],direct_ranges=True)
        with patch("owner_embedded_smart_seek._cue",side_effect=[
                (0,1000,"Synthetic EN 0"), SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT"),
                (4000,5000,"Synthetic EN 2")]):
            result=capture(rd())
        self.assertEqual(tuple(x[0] for x in result.cues),(0,2))
        self.assertEqual(result.state,"SMART_SEEK_RANGE_TIMEOUT")
        self.assertEqual(result.range_reason,"SMART_SEEK_RANGE_TIMEOUT")
        with patch("owner_embedded_smart_seek._cue",side_effect=[
                SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT"),
                SmartSeekUnavailable("SMART_SEEK_TIME_BUDGET")]):
            bounded=capture(rd())
        self.assertEqual(bounded.state,"SMART_SEEK_TIME_BUDGET")
        self.assertEqual(bounded.range_reason,"SMART_SEEK_RANGE_TIMEOUT")
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            save_capture(root,result)
            final=capture(rd(),prior=load_capture(root,"b"*64,len(blob)))
            self.assertEqual(final.new_cues,1)
            self.assertEqual(tuple(x[0] for x in final.cues),(0,1,2))
            self.assertEqual(final.state,"SMART_SEEK_INDEX_CAPTURED")

    def test_avd13_productive_continuation_yields_after_distinct_cold_timeouts(self):
        from unittest.mock import patch
        from owner_embedded_smart_seek import EmbeddedIndex
        p = 65536
        size = 7*p
        index = EmbeddedIndex("b"*64,size,7,1000000,0,size,"c"*64,
                              tuple((i*2000,i*p,0) for i in range(6)))
        prior = EmbeddedCapture(index,((0,0,1000,"EN0"),),"SMART_SEEK_RESTORED",0)
        def run(failed, *, saved=prior, warm=(1,), max_new=120, buffered=False):
            calls = []
            cache = {"Hash":H,"PiecesLength":p,"PiecesCount":7,
                     "Pieces":{str(i):{"Id":i,"Completed":True} for i in warm}}
            def fetch(lo,hi):
                i = lo//p
                calls.append(i)
                if i in failed:
                    raise SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT")
                return b"x"*(hi-lo+1)
            rd = WarmRangeReader(size=size,torrent_hash=H,source_fingerprint="b"*64,
                cache_fetch=lambda:cache,range_fetch=fetch,direct_ranges=True)
            def cue(reader, idx, point, clusters):
                reader.get(point[1],1)
                start = point[0]
                return start,start+1000,"EN"+str(point[1]//p)
            with patch("owner_embedded_smart_seek._cue",side_effect=cue):
                result = capture(rd,prior=saved,max_new=max_new,buffered_continuation=buffered)
            return result,calls
        first,calls = run({2,3,4})
        self.assertEqual(calls,[1,2,3])
        self.assertEqual(first.cues[:1],prior.cues)
        self.assertEqual(tuple(x[0] for x in first.cues),(0,1))
        self.assertEqual(first.range_reason,"SMART_SEEK_RANGE_TIMEOUT")
        self.assertEqual(first.new_cues,1)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            save_capture(root,first)
            final,calls=run(set(),saved=load_capture(root,"b"*64,size),warm=())
        self.assertEqual(calls,[2,3,4,5])
        self.assertEqual(tuple(x[0] for x in final.cues),tuple(range(6)))
        self.assertEqual(final.cues[:2],first.cues)
        # Without new progress, two failures must not starve later ranges.
        no_progress,calls=run({1,2},warm=())
        self.assertEqual(calls,[1,2,3,4,5])
        self.assertEqual(tuple(x[0] for x in no_progress.cues),(0,3,4,5))
        # Successful cold reads reset the streak.
        recovered,calls=run({2,4},warm=())
        self.assertEqual(calls,[1,2,3,4,5])
        self.assertEqual(tuple(x[0] for x in recovered.cues),(0,1,3,5))
        # Explicit AVD-15 continuation inherits the same productive yield.
        short,calls=run({2,3,4},max_new=60,buffered=True)
        self.assertEqual(calls,[1,2,3])
        self.assertEqual(short.cues,first.cues)
        # Eight-cue startup retains AVD-12 behavior.
        startup,calls=run({2,3,4},max_new=8)
        self.assertEqual(calls,[1,2,3,4,5])
        self.assertEqual(tuple(x[0] for x in startup.cues),(0,1,5))

    def test_invalid_vint_is_cue_local_only_for_manual_capture(self):
        blob = fixture()
        old = b"\x87\x00\x00\x00Synthetic EN 1"
        self.assertEqual(blob.count(old), 1)
        bad = blob.replace(old, b"\x00" + old[1:], 1)
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,
               "Pieces":{"0":{"Id":0,"Completed":True}}}
        def rd(data, direct):
            return WarmRangeReader(size=len(data),torrent_hash=H,source_fingerprint="b"*64,
                cache_fetch=lambda:cache,range_fetch=lambda lo,hi:data[lo:hi+1],
                direct_ranges=direct)
        with self.assertRaisesRegex(SmartSeekUnavailable,"INVALID_VINT"):
            capture(rd(bad,False))
        partial=capture(rd(bad,True))
        self.assertEqual(tuple(x[0] for x in partial.cues),(0,2))
        self.assertEqual(partial.range_reason,"SMART_SEEK_CUE_INVALID_VINT")
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            save_capture(root,partial)
            unchanged=capture(rd(bad,True),prior=load_capture(root,"b"*64,len(blob)))
            self.assertEqual(unchanged.new_cues,0)
            self.assertEqual(unchanged.cues,partial.cues)
            final=capture(rd(blob,True),prior=load_capture(root,"b"*64,len(blob)))
            self.assertEqual(tuple(x[0] for x in final.cues),(0,1,2))
            self.assertEqual(final.state,"SMART_SEEK_INDEX_CAPTURED")

    def test_direct_prefers_available_cues_without_resetting_index(self):
        from unittest.mock import patch
        from owner_embedded_smart_seek import EmbeddedIndex
        p=65536
        cache={"Hash":H,"PiecesLength":p,"PiecesCount":4,
               "Pieces":{"2":{"Id":2,"Completed":True},"3":{"Id":3,"Completed":True}}}
        index=EmbeddedIndex("b"*64,4*p,7,1000000,0,4*p,"c"*64,
                            ((0,0,0),(2000,2*p,0)))
        prior=EmbeddedCapture(index,(),"SMART_SEEK_RESTORED",0)
        rd=WarmRangeReader(size=4*p,torrent_hash=H,source_fingerprint="b"*64,
            cache_fetch=lambda:cache,range_fetch=lambda lo,hi:b"x"*(hi-lo+1),direct_ranges=True)
        with patch("owner_embedded_smart_seek._cue",return_value=(2000,3000,"EN")) as cue:
            result=capture(rd,prior=prior,max_new=1)
        self.assertEqual(result.cues[0][0],1)
        self.assertEqual(cue.call_args.args[2],index.points[1])

    def test_no_range_until_fresh_cache_proves_ready(self):
        size = 2 * 65536
        calls = []
        cache = {"Hash":H, "PiecesLength":65536, "PiecesCount":2,
                 "Pieces":{"0":{"Id":0,"Completed":True}}, "Readers":[]}
        def fetch(lo, hi):
            calls.append((lo, hi))
            return b"x"*(hi-lo+1)
        reader = WarmRangeReader(size=size,torrent_hash=H,source_fingerprint="b"*64,cache_fetch=lambda:cache,range_fetch=fetch)
        self.assertEqual(reader.get(0, 2), b"xx")
        with self.assertRaisesRegex(SmartSeekUnavailable, "WAIT_CACHE"):
            reader.get(65536, 2)
        self.assertEqual(calls, [(0,65535)])
        cache["Pieces"]["1"]={"Id":1,"Completed":True}
        self.assertEqual(reader.get(65536,2),b"xx")
        self.assertEqual(calls,[(0,65535),(65536,131071)])

    def test_manual_direct_cold_multifile_index_and_cues(self):
        blob = fixture()
        p = 65536
        # Exact selected-file HTTP offsets work independently of global
        # torrent order. No completed piece and no known physical offset.
        cache = {"Hash": H, "PiecesLength": p, "PiecesCount": 3, "Pieces": {}}
        calls = []
        def fetch(lo, hi):
            calls.append((lo, hi))
            return blob[lo:hi+1]
        def reader(direct):
            return WarmRangeReader(size=len(blob), torrent_size=3*p,
                torrent_hash=H, source_fingerprint="b"*64,
                cache_fetch=lambda: cache, range_fetch=fetch,
                direct_ranges=direct)
        with self.assertRaisesRegex(SmartSeekUnavailable, "WAIT_CACHE"):
            capture(reader(False))
        self.assertEqual(calls, [])
        first = capture(reader(True), max_new=1)
        self.assertEqual(first.new_cues, 1)
        self.assertEqual(first.index.track, 7)
        self.assertEqual(calls, [(0, len(blob)-1)])
        final = capture(reader(True), prior=first)
        self.assertEqual(final.new_cues, 2)
        self.assertEqual(final.cues, tuple(
            (i, 2000*i, 2000*i+1000, "Synthetic EN "+str(i)) for i in range(3)))
        before = list(calls)
        self.assertEqual(capture(reader(True), prior=final).new_cues, 0)
        self.assertEqual(calls, before)

    def test_direct_still_rejects_short_range_and_changed_identity(self):
        p = 65536
        cache = {"Hash": H, "PiecesLength": p, "PiecesCount": 3, "Pieces": {}}
        def reader(fetch):
            return WarmRangeReader(size=2*p, torrent_size=3*p, torrent_hash=H,
                source_fingerprint="b"*64, cache_fetch=lambda: cache,
                range_fetch=fetch, direct_ranges=True)
        rd = reader(lambda lo, hi: b"x"*(hi-lo))
        with self.assertRaisesRegex(SmartSeekUnavailable, "RANGE_SHORT"):
            rd.get(0, 1)
        self.assertEqual(rd.windows, {})
        self.assertEqual((rd.requests, rd.bytes), (1, p))
        def changed(lo, hi):
            cache["Hash"] = "c"*40
            return b"x"*(hi-lo+1)
        rd = reader(changed)
        with self.assertRaisesRegex(SmartSeekUnavailable, "CACHE_IDENTITY"):
            rd.get(p, 1)
        self.assertEqual(rd.windows, {})

    def test_path_sorted_file_stats_is_not_piece_offset(self):
        doc={"hash":H,"torrent_size":100,
             "file_stats":[{"id":1,"path":"b.mkv","length":100}]}
        self.assertEqual(selected_file_layout(doc,H,1,"b.mkv",100),100)
        doc["file_stats"].append({"id":2,"path":"a.mkv","length":10})
        with self.assertRaisesRegex(SmartSeekUnavailable,"PIECE_MAPPING_UNVERIFIED"):
            selected_file_layout(doc,H,1,"b.mkv",100)
        doc["torrent_size"] = 110
        self.assertEqual(selected_file_layout(doc,H,1,"b.mkv",100),110)
        with self.assertRaisesRegex(SmartSeekUnavailable,"MEDIA_CHANGED"):
            selected_file_layout(doc,H,1,"a.mkv",100)

    def test_avd14_missing_inventory_is_only_deferred_in_direct_capture(self):
        row = {"id": 1, "path": "Synthetic.mkv", "length": 100}
        for doc in ({"hash": H, "torrent_size": 100},
                    {"hash": H, "torrent_size": 100, "file_stats": []},
                    {"hash": H, "torrent_size": 0, "file_stats": [row]},
                    {"hash": H, "file_stats": [row]}):
            with self.assertRaisesRegex(SmartSeekUnavailable, "PIECE_MAPPING_UNVERIFIED"):
                selected_file_layout(doc, H, 1, "Synthetic.mkv", 100)
            with self.assertRaisesRegex(SmartSeekUnavailable, "METADATA_UNAVAILABLE"):
                selected_file_layout(doc, H, 1, "Synthetic.mkv", 100, defer_missing=True)
        for doc in ({"hash": H, "torrent_size": 99, "file_stats": []},
                    {"hash": H, "torrent_size": "100", "file_stats": []},
                    {"hash": H, "torrent_size": 100, "file_stats": {}},
                    {"hash": H, "torrent_size": 100, "file_stats": [row, row]}):
            with self.assertRaisesRegex(SmartSeekUnavailable, "PIECE_MAPPING_UNVERIFIED"):
                selected_file_layout(doc, H, 1, "Synthetic.mkv", 100, defer_missing=True)
        with self.assertRaisesRegex(SmartSeekUnavailable, "MEDIA_CHANGED"):
            selected_file_layout({"hash": H, "file_stats": [row]}, H, 1,
                                 "Other.mkv", 100, defer_missing=True)
        with self.assertRaisesRegex(SmartSeekUnavailable, "MEDIA_CHANGED"):
            selected_file_layout({"hash": "c"*40, "file_stats": []}, H, 1,
                                 "Synthetic.mkv", 100, defer_missing=True)
        self.assertEqual(selected_file_layout({"hash": H, "torrent_size": 100,
                         "file_stats": [row]}, H, 1, "Synthetic.mkv", 100,
                         defer_missing=True), 100)

    def test_multifile_warm_union_and_internal_read_ahead(self):
        from owner_embedded_smart_seek import STREAM_BUFFER
        p = 65536
        # Selected MKV could be first OR last in metainfo, regardless of ID.
        # Only the conservative union permits a file-relative range.
        size, total = 20*p, 21*p
        cache = {"Hash":H,"PiecesLength":p,"PiecesCount":21,
                 "Pieces":{"0":{"Id":0,"Completed":True}}}
        calls = []
        def fetch(lo, hi):
            calls.append((lo, hi))
            return b"x"*(hi-lo+1)
        reader=WarmRangeReader(size=size,torrent_size=total,torrent_hash=H,
            source_fingerprint="b"*64,cache_fetch=lambda:cache,range_fetch=fetch)
        with self.assertRaisesRegex(SmartSeekUnavailable,"WAIT_CACHE"):
            reader.get(0,1)
        self.assertEqual(calls,[])
        cache["Pieces"]["1"]={"Id":1,"Completed":True}
        self.assertEqual(reader.get(0,1),b"x")
        self.assertEqual(calls,[(0,p-1)])
        buffered=WarmRangeReader(size=size,torrent_size=total,torrent_hash=H,
            stream_buffer=STREAM_BUFFER,source_fingerprint="b"*64,
            cache_fetch=lambda:cache,range_fetch=fetch)
        with self.assertRaisesRegex(SmartSeekUnavailable,"WAIT_CACHE"):
            buffered.get(0,1)
        for i in range(21):
            cache["Pieces"][str(i)]={"Id":i,"Completed":True}
        self.assertEqual(buffered.get(0,1),b"x")
        self.assertEqual(calls,[(0,p-1),(0,p-1)])

    def test_eviction_after_range_does_not_admit_bytes(self):
        p=65536
        cache={"Hash":H,"PiecesLength":p,"PiecesCount":2,
               "Pieces":{"0":{"Id":0,"Completed":True},"1":{"Id":1,"Completed":True}}}
        def fetch(lo,hi):
            if lo == p:
                cache["Pieces"].pop("1",None)
            return b"x"*(hi-lo+1)
        reader=WarmRangeReader(size=2*p,torrent_hash=H,source_fingerprint="b"*64,
            cache_fetch=lambda:cache,range_fetch=fetch)
        self.assertEqual(reader.get(0,1),b"x")
        with self.assertRaisesRegex(SmartSeekUnavailable,"WAIT_CACHE"):
            reader.get(p,1)
        self.assertNotIn(p,reader.windows)
        self.assertEqual(reader.get(0,1),b"x") # earlier verified local copy survives
        self.assertEqual((reader.requests,reader.bytes),(2,2*p))

    def test_transient_mid_capture_preserves_new_cues(self):
        from unittest.mock import patch
        blob=fixture()
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,
               "Pieces":{"0":{"Id":0,"Completed":True}}}
        reader=WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,
            cache_fetch=lambda:cache,range_fetch=lambda lo,hi:blob[lo:hi+1])
        with patch("owner_embedded_smart_seek._cue",side_effect=[
                (0,1000,"Synthetic EN 0"), SmartSeekUnavailable("SMART_SEEK_RANGE_SHORT")]):
            result=capture(reader)
        self.assertEqual(result.cues,((0,0,1000,"Synthetic EN 0"),))
        self.assertEqual(result.state,"SMART_SEEK_RANGE_SHORT")
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            save_capture(root,result)
            prior=load_capture(root,"b"*64,len(blob))
            final=capture(reader,prior=prior)
            self.assertEqual(final.new_cues,2)
            self.assertEqual(len(final.cues),3)

    def test_generic_index_capture_and_resume(self):
        blob=fixture()
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,
               "Pieces":{"0":{"Id":0,"Completed":True}},"Readers":[]}
        def rd():
            return WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,cache_fetch=lambda:cache,
                                   range_fetch=lambda lo,hi:blob[lo:hi+1])
        first=capture(rd(),max_new=1)
        self.assertEqual(first.new_cues,1)
        self.assertEqual(first.index.track,7)
        final=capture(rd(),prior=first)
        self.assertEqual(final.new_cues,2)
        self.assertEqual(final.cues,tuple((i,2000*i,2000*i+1000,"Synthetic EN "+str(i)) for i in range(3)))
        self.assertEqual(final.state,"SMART_SEEK_INDEX_CAPTURED")
        self.assertEqual(capture(rd(),prior=final).new_cues,0)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            save_capture(root,first)
            restored = load_capture(root,"b"*64,len(blob))
            self.assertEqual(restored.cues,first.cues)
            self.assertEqual(restored.index,first.index)
            save_capture(root,final)
            restored = load_capture(root,"b"*64,len(blob))
            self.assertEqual(restored.cues,final.cues)
            self.assertEqual(len(list(root.rglob("capture-*.json"))),2)
            # Metadata and all media bytes now evicted. A completed index
            # still restores without another HTTP range request.
            cache["Pieces"]={}
            no_read = WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,
                                       cache_fetch=lambda:cache,
                                       range_fetch=lambda *_: self.fail("unexpected range"))
            self.assertEqual(capture(no_read,prior=restored).cues,final.cues)
            self.assertEqual(no_read.requests,0)
            cache["Pieces"]={"0":{"Id":0,"Completed":True}}

        other = WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="c"*64,
                                cache_fetch=lambda:cache,range_fetch=lambda lo,hi:blob[lo:hi+1])
        with self.assertRaisesRegex(SmartSeekUnavailable,"CHECKPOINT_IDENTITY"):
            capture(other,prior=final)

    def test_selected_capture_startup_yields_at_eight_before_full_capture(self):
        from owner_embedded_smart_seek import selected_capture, prepare_segments
        from owner_selected_file_resolver import TorrServerSelectedFile
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from matcher import Media
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from unittest.mock import patch
        blob=fixture(24)
        doc={"hash":H,"torrent_size":len(blob),"file_stats":[
            {"id":1,"path":"Synthetic.mkv","length":len(blob)}]}
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":1,
               "Pieces":{"0":{"Id":0,"Completed":True}},"Torrent":doc}
        cfg=OwnerLocalTorrServer("test-profile",8090)
        media=Media("test-profile",H,1,"Synthetic.mkv")
        selected=TorrServerSelectedFile(1,"Synthetic.mkv",len(blob))
        def post(base,path,body,cap):return doc if path=="/torrents" else cache
        def fetch(base,h,i,size,lo,hi):return blob[lo:hi+1]
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            with patch("owner_embedded_smart_seek._post",side_effect=post), \
                 patch("owner_embedded_smart_seek._range",side_effect=fetch) as ranges:
                first=selected_capture(cfg,media,selected,private_root=root,direct_ranges=True)
                self.assertEqual(len(first.cues),8)
                before=ranges.call_count
                native_files=doc["file_stats"]
                doc["file_stats"]=[]
                with self.assertRaisesRegex(SmartSeekUnavailable,"METADATA_UNAVAILABLE"):
                    selected_capture(cfg,media,selected,private_root=root,direct_ranges=True)
                self.assertEqual(ranges.call_count,before)
                doc["file_stats"]=native_files
                restored=selected_capture(cfg,media,selected,private_root=root,direct_ranges=True)
                self.assertEqual(restored.cues,first.cues)
                self.assertEqual(ranges.call_count,before)
                worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                    glossary={},runner=FakeAntigravity(),first_window_cues=20)
                prepare_segments(root,restored,worker,fast_start=True)
                final=selected_capture(cfg,media,selected,private_root=root,direct_ranges=True)
                self.assertEqual(len(final.cues),24)
                self.assertEqual(final.cues[:8],first.cues)
            with tempfile.TemporaryDirectory() as other:
                with patch("owner_embedded_smart_seek._post",side_effect=post), \
                     patch("owner_embedded_smart_seek._range",side_effect=fetch):
                    legacy=selected_capture(cfg,media,selected,private_root=Path(other),direct_ranges=False)
                self.assertEqual(len(legacy.cues),24)
        print("FFV_OFFLINE_WORK_UNITS baseline=24 startup=8 reduction=66.7%")

    def test_fast_start_offline_first_segment_and_legacy_membership(self):
        from owner_embedded_smart_seek import (EmbeddedIndex, STARTUP_CUES,
            prepare_segments, read_segments, translate_segments)
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        points=tuple((i*2000,i*10,0) for i in range(130))
        index=EmbeddedIndex("b"*64,10000,7,1000000,0,10000,"c"*64,points)
        def snap(n):
            return EmbeddedCapture(index,tuple((i,i*2000,i*2000+1000,
                "Synthetic EN %d"%i) for i in range(n)),"SMART_SEEK_PARTIAL",n)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            provider=FakeAntigravity()
            worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                glossary={},runner=provider,first_window_cues=20)
            first=snap(STARTUP_CUES)
            save_capture(root,first)
            self.assertEqual(prepare_segments(root,first,worker),())
            early=translate_segments(root,first,worker,fast_start=True)
            self.assertEqual(len(early.ordinals),8)
            self.assertEqual(early.voice_runs,(tuple(range(8)),))
            initial=read_segments(root,first,worker)[0]
            final=snap(130)
            save_capture(root,final)
            done=translate_segments(root,final,worker,fast_start=True)
            self.assertTrue(done.index_complete)
            self.assertEqual([len(x) for x in provider.calls],[8,120,2])
            self.assertEqual(read_segments(root,final,worker)[0],initial)
            self.assertEqual(translate_segments(root,final,worker,fast_start=True),done)
            self.assertEqual(len(provider.calls),3)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                glossary={},runner=FakeAntigravity(),first_window_cues=20)
            first=snap(3)
            save_capture(root,first)
            self.assertEqual(len(prepare_segments(root,first,worker,fast_start=True)[0].ordinals),3)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                glossary={},runner=FakeAntigravity(),first_window_cues=20)
            old=snap(20)
            save_capture(root,old)
            legacy=prepare_segments(root,old,worker)[0]
            final=snap(130)
            save_capture(root,final)
            self.assertEqual(prepare_segments(root,final,worker,fast_start=True)[0],legacy)

    def test_avd15_offline_compare_startup_schedules(self):
        """Test-only schedule harness; production selection is unchanged."""
        from owner_embedded_smart_seek import (
            _checkpoint_dir, _segment_from_capture, _segment_record,
            _validate_capture, read_segments, translate_segments,
        )
        from automatic_lean120_worker import AutomaticLean120Worker, _commit_new, _json_bytes
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from hashlib import sha256
        blob = fixture(502)
        count = (len(blob) + 65535) // 65536
        cache = {"Hash": H, "PiecesLength": 65536, "PiecesCount": count,
                 "Pieces": {str(i): {"Id": i, "Completed": True}
                            for i in range(count)}, "Readers": []}
        def reader():
            return WarmRangeReader(size=len(blob), torrent_hash=H,
                source_fingerprint="b"*64, direct_ranges=True,
                cache_fetch=lambda: cache, range_fetch=lambda lo, hi: blob[lo:hi+1])
        expected = ((8,120,120,120,120,14),
                    (8,60,120,120,120,74),
                    (8,30,90,120,120,120,14))
        for schedule in expected:
            with self.subTest(schedule=schedule), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                provider = FakeAntigravity()
                worker = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                    glossary={}, runner=provider, first_window_cues=20)
                saved = None
                previous = ()
                frozen = {}
                for n in schedule:
                    saved = capture(reader(), prior=saved, max_new=n)
                    self.assertEqual(saved.new_cues, n)
                    save_capture(root, saved)
                    saved = load_capture(root, "b"*64, len(blob))
                    found = _validate_capture(saved, "b"*64, len(blob))
                    prior = read_segments(root, saved, worker)
                    self.assertEqual(prior, previous)
                    used = {o for seg in prior for o in seg.ordinals}
                    pending = tuple(sorted(set(found)-used))
                    self.assertEqual(len(pending), n)
                    # Simulate only the proposed admission boundary, through the
                    # original immutable segment record and job fingerprint.
                    seg = _segment_from_capture(saved, found, worker,
                                                len(prior)+1, pending)
                    _commit_new(_checkpoint_dir(root, "b"*64) /
                                ("segment-%05d.json" % seg.number),
                                _json_bytes(_segment_record(seg)))
                    aggregate = translate_segments(root, saved, worker, fast_start=True)
                    self.assertEqual(aggregate.ordinals, tuple(sorted(found)))
                    self.assertEqual(aggregate.sha256, sha256(aggregate.payload).hexdigest())
                    previous = read_segments(root, saved, worker)
                    self.assertEqual(previous, prior+(seg,))
                    self.assertEqual({p:p.read_bytes() for p in frozen}, frozen)
                    frozen.update({p:p.read_bytes() for p in root.rglob("segment-*.json")})
                    frozen.update({p:p.read_bytes() for p in root.rglob("batch-*.json")})
                    calls = len(provider.calls)
                    self.assertEqual(translate_segments(root, saved, worker, fast_start=True),
                                     aggregate)
                    self.assertEqual(len(provider.calls), calls)
                self.assertTrue(aggregate.index_complete)
                self.assertEqual(len(aggregate.ordinals), 502)
                self.assertEqual([len(c) for c in provider.calls], list(schedule))
                self.assertEqual({p:p.read_bytes() for p in frozen}, frozen)
                print("AVD15_OFFLINE_SCHEDULE="+"-".join(map(str,schedule))+
                      " CUES=502 CALLS="+str(len(provider.calls))+" RESUME_NO_REPLAY")

    def test_avd16_warm_group_reduces_round_trips_without_cold_overread(self):
        from owner_embedded_smart_seek import WINDOW
        size=WINDOW*8
        blob=bytes(range(256))*(size//256)
        for optimize,warm,expected in ((False,True,4),(True,True,1),(True,False,4)):
            with self.subTest(optimize=optimize,warm=warm):
                calls=[]
                def fetch(lo,hi):
                    calls.append((lo,hi))
                    return blob[lo:hi+1]
                cache={"Hash":H,"PiecesLength":WINDOW,"PiecesCount":8,
                    "Pieces":{str(i):{"Id":i,"Completed":warm} for i in range(8)},"Readers":[]}
                reader=WarmRangeReader(size=size,torrent_hash=H,source_fingerprint="b"*64,
                    direct_ranges=True,optimize=optimize,cache_fetch=lambda:cache,range_fetch=fetch)
                reader.group_hints.update(i*WINDOW for i in range(4))
                for i in range(4):
                    self.assertEqual(reader.get(i*WINDOW+19,12),blob[i*WINDOW+19:i*WINDOW+31])
                self.assertEqual(len(calls),expected)
                self.assertEqual(reader.metrics["cache_calls"],1+2*expected)
                self.assertEqual(reader.bytes,4*WINDOW)
                if optimize and not warm:
                    self.assertTrue(all(hi-lo+1==WINDOW for lo,hi in calls))
    def test_avd16_warm_group_transient_falls_back_but_identity_does_not(self):
        from owner_embedded_smart_seek import WINDOW
        size=WINDOW*4
        cache={"Hash":H,"PiecesLength":WINDOW,"PiecesCount":4,
               "Pieces":{str(i):{"Id":i,"Completed":True} for i in range(4)},"Readers":[]}
        for code in ("SMART_SEEK_RANGE_TIMEOUT","SMART_SEEK_RANGE_MISMATCH"):
            with self.subTest(code=code):
                calls=[]
                def fetch(lo,hi):
                    calls.append((lo,hi))
                    if hi-lo+1>WINDOW:raise SmartSeekUnavailable(code)
                    return b"x"*(hi-lo+1)
                reader=WarmRangeReader(size=size,torrent_hash=H,source_fingerprint="b"*64,
                    direct_ranges=True,optimize=True,cache_fetch=lambda:cache,range_fetch=fetch)
                reader.group_hints.update(i*WINDOW for i in range(4))
                if code.endswith("MISMATCH"):
                    with self.assertRaisesRegex(SmartSeekUnavailable,code):reader.get(0,12)
                    self.assertEqual(len(calls),1)
                    self.assertEqual(reader.windows,{})
                else:
                    self.assertEqual(reader.get(0,12),b"x"*12)
                    self.assertEqual(len(calls),2)
                    self.assertEqual(reader.metrics["fallback"],1)
    def test_avd16_sparse_warm_index_does_not_prefetch_unneeded_windows(self):
        from owner_embedded_smart_seek import WINDOW
        size=WINDOW*8
        cache={"Hash":H,"PiecesLength":WINDOW,"PiecesCount":8,
               "Pieces":{str(i):{"Id":i,"Completed":True} for i in range(8)},"Readers":[]}
        calls=[]
        def fetch(lo,hi):
            calls.append((lo,hi))
            return b"x"*(hi-lo+1)
        reader=WarmRangeReader(size=size,torrent_hash=H,source_fingerprint="b"*64,
            direct_ranges=True,optimize=True,cache_fetch=lambda:cache,range_fetch=fetch)
        reader.group_hints.update((0,4*WINDOW))
        self.assertEqual(reader.get(0,12),b"x"*12)
        self.assertEqual(reader.get(4*WINDOW,12),b"x"*12)
        self.assertEqual(calls,[(0,WINDOW-1),(4*WINDOW,5*WINDOW-1)])
        self.assertEqual(reader.bytes,2*WINDOW)

    def test_avd16_playback_priority_and_cooperative_stop(self):
        blob=fixture(100)
        count=(len(blob)+65535)//65536
        cache={"Hash":H,"PiecesLength":65536,"PiecesCount":count,
            "Pieces":{str(i):{"Id":i,"Completed":True} for i in range(count)},"Readers":[]}
        def reader():
            return WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,
                direct_ranges=True,cache_fetch=lambda:cache,range_fetch=lambda lo,hi:blob[lo:hi+1])
        first=capture(reader(),max_new=8)
        from unittest.mock import patch
        import owner_embedded_smart_seek as smart
        original=smart._cue
        seen=[]
        def observe(rd,idx,point,clusters):
            seen.append(point[0])
            return original(rd,idx,point,clusters)
        baseline=capture(reader(),prior=first,max_new=8)
        with patch.object(smart,"_cue",side_effect=observe):
            later=capture(reader(),prior=first,max_new=8,playback_position=38000)
        self.assertEqual(seen[:2],[28000,30000])
        self.assertEqual(later.cues,baseline.cues)
        stopped=capture(reader(),prior=later,max_new=2,stop_capture=lambda:True)
        self.assertEqual(stopped.cues,later.cues)

    def test_avd16_provider_call_count_preserved_for_full_warm_cohorts(self):
        from owner_embedded_smart_seek import read_segments,translate_segments,next_segment_limit
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity,PROFILE
        for n in (503,1073):
            records=[]
            for optimize in (False,True):
                blob=fixture(n)
                count=(len(blob)+65535)//65536
                cache={"Hash":H,"PiecesLength":65536,"PiecesCount":count,
                    "Pieces":{str(i):{"Id":i,"Completed":True} for i in range(count)},"Readers":[]}
                with tempfile.TemporaryDirectory() as tmp:
                    root=Path(tmp)
                    fake=FakeAntigravity()
                    worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                        glossary={},runner=fake,first_window_cues=20)
                    saved=None;plans=()
                    while saved is None or not saved.index_complete:
                        rd=WarmRangeReader(size=len(blob),torrent_hash=H,source_fingerprint="b"*64,
                            direct_ranges=True,optimize=optimize,cache_fetch=lambda:cache,
                            range_fetch=lambda lo,hi:blob[lo:hi+1])
                        target=next_segment_limit(plans,fast_start=True,buffered=True)
                        saved=capture(rd,prior=saved,max_new=target,
                            playback_position=2*(len(saved.cues)+target)*1000 if optimize and saved else None)
                        save_capture(root,saved)
                        aggregate=translate_segments(root,saved,worker,fast_start=True,buffered=True)
                        plans=read_segments(root,saved,worker)
                    self.assertTrue(aggregate.index_complete)
                    count_before=len(fake.calls)
                    translate_segments(root,saved,worker,fast_start=True,buffered=True)
                    self.assertEqual(len(fake.calls),count_before)
                    records.append(([len(c) for c in fake.calls], [p.ordinals for p in plans]))
            self.assertEqual(records[0],records[1])
            self.assertEqual(records[1][0], [8,30,70]+([120]*3+[35] if n==503 else [120]*8+[5]))

    def test_avd16_fixed_buffer_and_existing_pool_overlap(self):
        from owner_embedded_smart_seek import (
            EmbeddedIndex, read_segments, translate_segments, next_segment_limit,
        )
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from threading import Event
        index = EmbeddedIndex("b"*64,10000,7,1000000,0,10000,"c"*64,
                              tuple((i*2000,i*10,0) for i in range(228)))
        def snap(n):
            return EmbeddedCapture(index,tuple((i,i*2000,i*2000+1000,"Line %d"%i)
                for i in range(n)),"SMART_SEEK_PARTIAL",n)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            provider = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                glossary={},runner=provider,first_window_cues=20,parallel_batches=3)
            first = snap(8)
            save_capture(root,first)
            entered, published = Event(), Event()
            def capture_next(plans):
                self.assertEqual(next_segment_limit(plans,fast_start=True,buffered=True),30)
                entered.set()
                if not published.wait(5):
                    raise AssertionError("VI must publish before capture drains")
                save_capture(root,snap(38))
            def publish(aggregate):
                self.assertTrue(entered.wait(5))
                self.assertEqual(aggregate.ordinals,tuple(range(8)))
                published.set()
            first_vi = translate_segments(root,first,worker,fast_start=True,
                buffered=True,on_aggregate=publish,on_capture_next=capture_next)
            self.assertEqual(len(first_vi.ordinals),8)
            ready = load_capture(root,"b"*64,10000)
            self.assertEqual(len(ready.cues),38)
            self.assertEqual([len(p.ordinals) for p in read_segments(root,ready,worker)],[8])
            second_vi = translate_segments(root,ready,worker,fast_start=True,buffered=True)
            self.assertEqual(len(second_vi.ordinals),38)
            self.assertEqual([len(p.ordinals) for p in read_segments(root,ready,worker)],[8,30])
            self.assertEqual(next_segment_limit(read_segments(root,ready,worker),
                fast_start=True,buffered=True),70)
            third = snap(108)
            save_capture(root,third)
            self.assertEqual(len(translate_segments(root,third,worker,fast_start=True,buffered=True).ordinals),108)
            final = snap(228)
            save_capture(root,final)
            self.assertTrue(translate_segments(root,final,worker,fast_start=True,buffered=True).index_complete)
            self.assertEqual([len(c) for c in provider.calls],[8,30,70,120])
            translate_segments(root,final,worker,fast_start=True,buffered=True,
                on_capture_next=lambda _: self.fail("no capture on replay"))
            self.assertEqual(len(provider.calls),4)

    def test_avd16_new_schedule_preserves_legacy_60_segment_and_tail(self):
        from unittest.mock import patch
        from owner_embedded_smart_seek import EmbeddedIndex,read_segments,translate_segments,next_segment_limit
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity,PROFILE
        index=EmbeddedIndex("b"*64,10000,7,1000000,0,10000,"c"*64,
                            tuple((i*2000,i*10,0) for i in range(188)))
        def snap(n):
            return EmbeddedCapture(index,tuple((i,i*2000,i*2000+1000,"Line %d"%i)
                for i in range(n)),"SMART_SEEK_PARTIAL",n)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            fake=FakeAntigravity()
            worker=AutomaticLean120Worker(state_root=root/"p2",profile=PROFILE,
                glossary={},runner=fake,first_window_cues=20)
            old=snap(68)
            save_capture(root,old)
            with patch("owner_embedded_smart_seek.SECOND_BUFFER_CUES",60):
                translate_segments(root,old,worker,fast_start=True,buffered=True)
            plans=read_segments(root,old,worker)
            self.assertEqual([len(p.ordinals) for p in plans],[8,60])
            self.assertEqual(next_segment_limit(plans,fast_start=True,buffered=True),120)
            frozen={p:p.read_bytes() for p in root.rglob("segment-*.json")}
            frozen.update({p:p.read_bytes() for p in root.rglob("batch-*.json")})
            final=snap(188)
            save_capture(root,final)
            result=translate_segments(root,final,worker,fast_start=True,buffered=True)
            self.assertTrue(result.index_complete)
            self.assertEqual([len(c) for c in fake.calls],[8,60,120])
            self.assertEqual({p:p.read_bytes() for p in frozen},frozen)

    def test_pgs_blank_lines_repair_handoff_without_rewriting_capture_or_jobs(self):
        from owner_embedded_smart_seek import (
            EmbeddedIndex, _segment_handoff, read_segments, translate_segments,
        )
        from automatic_lean120_worker import AutomaticLean120Worker
        from assumed_source_handoff import AssumedEnglishSubtitle
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from cue_pipeline import Cue, parse_cues, render
        from dataclasses import replace

        points = tuple((i * 2000, i * 10, 0) for i in range(129))
        index = EmbeddedIndex("b"*64, 10000, 7, 1000000, 0, 10000,
                              "c"*64, points, "ja", "zlib")
        bad = {9: "一行目\n\n二行目",
               55: "一行目\r\n \t\r\n二行目",
               128: "一行目\n\u3000\n二行目"}
        def captured(n):
            cues = tuple((i, i*2000, i*2000+1000,
                          bad.get(i, "日本語\n台詞" if i < 8 else "日本語"))
                         for i in range(n) if i != 8)
            return EmbeddedCapture(index, cues, "SMART_SEEK_PARTIAL",
                                   len(cues), cleared=(8,) if n > 8 else ())

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            provider = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                glossary={}, runner=provider, first_window_cues=20)
            first = captured(8)
            save_capture(root, first)
            early = translate_segments(root, first, worker, fast_start=True)
            initial, = read_segments(root, first, worker)
            legacy_bytes = render(tuple(Cue(i, *row[1:])
                                  for i, row in enumerate(first.cues, 1)), "srt")
            self.assertEqual(initial.handoff.source_bytes, legacy_bytes)
            legacy = AssumedEnglishSubtitle.from_supplied(
                media_key=initial.handoff.media_key, fmt="srt",
                source_bytes=legacy_bytes, source_language="ja")
            self.assertEqual(initial.job, worker.job_fingerprint(legacy))
            final = captured(129)
            save_capture(root, final)
            files = {p: p.read_bytes() for p in root.rglob("capture-*.json")}
            files.update({p: p.read_bytes() for p in root.rglob("segment-*.json")})
            self.assertTrue(files)
            pending = final.cues[8:]
            raw = render(tuple(Cue(i, *row[1:])
                               for i, row in enumerate(pending, 1)), "srt")
            with self.assertRaisesRegex(ValueError, "SRT_SEQUENCE_REQUIRED"):
                parse_cues(raw, "srt")
            # Text-source behavior must remain unchanged, even for invalid input.
            found = {o: (start, end, text) for o, start, end, text in final.cues}
            with self.assertRaisesRegex(ValueError, "SRT_SEQUENCE_REQUIRED"):
                _segment_handoff(replace(index, bitmap_compression=None),
                                 found, tuple(row[0] for row in pending))
            done = translate_segments(root, final, worker, fast_start=True)
            plans = read_segments(root, final, worker)
            self.assertEqual(plans[0], initial)
            self.assertEqual([len(p.ordinals) for p in plans], [8, 120])
            self.assertEqual([len(c) for c in provider.calls], [8, 120])
            self.assertEqual(done.ordinals, tuple(row[0] for row in final.cues))
            self.assertTrue(done.index_complete)
            new_cues = parse_cues(plans[1].handoff.source_bytes, "srt")
            self.assertEqual(len(new_cues), 120)
            for ordinal, cue in zip(plans[1].ordinals, new_cues):
                self.assertEqual((cue.start_ms, cue.end_ms), found[ordinal][:2])
                if ordinal in bad:
                    self.assertEqual(cue.text, "一行目\n二行目")
            self.assertEqual(parse_cues(done.payload, "srt")[:8],
                             parse_cues(early.payload, "srt"))
            self.assertEqual({p: p.read_bytes() for p in files}, files)
            self.assertEqual(translate_segments(root, final, worker, fast_start=True), done)
            self.assertEqual(len(provider.calls), 2)

    def test_segment_membership_survives_earlier_insert_and_provider_resume(self):
        from owner_embedded_smart_seek import (
            EmbeddedIndex, prepare_segments, read_segments, aggregate_segments,
            translate_segments,
        )
        from automatic_lean120_worker import AutomaticLean120Worker
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from cue_pipeline import parse_cues
        from unittest.mock import patch
        points = tuple((i * 2000, i * 10, 0) for i in range(145))
        index = EmbeddedIndex("b"*64, 10000, 7, 1000000, 0, 10000,
                              "c"*64, points)
        def captured(ids):
            return EmbeddedCapture(index, tuple((i, i*2000, i*2000+1000,
                "Synthetic EN %d" % i) for i in sorted(ids)), "SMART_SEEK_PARTIAL", len(ids))
        first = captured(range(100,120))
        final = captured(range(145))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            provider = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                glossary={}, runner=provider, first_window_cues=20)
            with self.assertRaisesRegex(SmartSeekUnavailable, "CAPTURE_NOT_COMMITTED"):
                prepare_segments(root, first, worker)
            save_capture(root, first)
            seg, = prepare_segments(root, first, worker)
            self.assertEqual(seg.ordinals, tuple(range(100,120)))
            self.assertIsNone(aggregate_segments(root, first, worker))
            revisions = []
            early = translate_segments(root, first, worker, on_aggregate=revisions.append)
            self.assertEqual(revisions, [early])
            self.assertEqual(early.ordinals, seg.ordinals)
            self.assertFalse(early.index_complete)
            save_capture(root, final)
            plans = prepare_segments(root, final, worker)
            self.assertEqual([len(p.ordinals) for p in plans], [20,120,5])
            self.assertEqual(plans[0], seg)
            self.assertEqual(plans, read_segments(root, final, worker))
            self.assertEqual(plans, prepare_segments(root, final, worker))
            full = translate_segments(root, final, worker, on_aggregate=revisions.append)
            self.assertEqual([len(ids) for ids in provider.calls], [20,120,5])
            self.assertEqual([len(a.ordinals) for a in revisions], [20,140,145])
            calls = list(provider.calls)
            self.assertEqual(translate_segments(root, final, worker), full)
            self.assertEqual(provider.calls, calls)
            with patch.object(worker, "run", side_effect=AssertionError("no provider")):
                latest = aggregate_segments(root, final, worker)
                self.assertEqual(latest.ordinals, tuple(range(145)))
                self.assertTrue(latest.index_complete)
                cues = parse_cues(latest.payload, "srt")
                self.assertEqual([c.start_ms for c in cues], [i*2000 for i in range(145)])
                self.assertEqual(cues[100].text, parse_cues(early.payload, "srt")[0].text)
            self.assertEqual(provider.calls, calls)
            # Profile/glossary changes must not silently create new job IDs.
            changed = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                glossary={"Synthetic":"Khác"}, runner=provider, first_window_cues=20)
            with self.assertRaisesRegex(SmartSeekUnavailable, "SEGMENT_CHECKPOINT_INVALID"):
                read_segments(root, final, changed)

    def test_catalog_keeps_embedded_partial_separate_and_binds_native_receipt(self):
        from dual_subtitle_catalog import DualSubtitleCatalog
        from owner_selected_file_resolver import TorrServerSelectedFile, _fingerprint
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from owner_embedded_smart_seek import EmbeddedIndex
        from matcher import Media
        from opensubtitles import SubtitleApiError
        from unittest.mock import patch
        media = Media("test-profile", H, 1, "Synthetic.mkv")
        fp = _fingerprint(media.server_profile_id, H, 1)
        selected = TorrServerSelectedFile(1, "Synthetic.mkv", 1000)
        index = EmbeddedIndex(fp, 1000, 7, 1000000, 0, 1000,
                              "c"*64, ((0,0,0),(2000,10,0)))
        saved = EmbeddedCapture(index, ((0,0,1000,"Synthetic EN"),),
                                "SMART_SEEK_PARTIAL", 1)
        reader = OwnerTorrServerEmbeddedEnglishReader(
            OwnerLocalTorrServer("test-profile", 8090))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            catalog = DualSubtitleCatalog(root, native=True)
            def capture_step(*args, **kwargs):
                save_capture(root, saved)
                return saved
            with patch.object(reader, "extract_warm", side_effect=capture_step) as step, \
                 patch("agy_v13_native_producer.retained_native_no_source") as proof:
                proof.return_value = False
                with self.assertRaisesRegex(SubtitleApiError, "NO_SOURCE_UNVERIFIED"):
                    catalog.capture_embedded(media, fp, selected, reader)
                step.assert_not_called()
                proof.return_value = True
                with self.assertRaisesRegex(SubtitleApiError, "SELECTION_INVALID"):
                    catalog.capture_embedded(media, fp,
                        TorrServerSelectedFile(2, "Synthetic.mkv", 1000), reader)
                step.assert_not_called()
                self.assertIsNone(catalog.read_embedded(media, fp, selected))
                self.assertEqual(catalog.capture_embedded(media, fp, selected, reader), saved)
                self.assertEqual(catalog.read_embedded(media, fp, selected).cues, saved.cues)
                self.assertIsNone(catalog.read(media, fp, "ai_en"))
                step.assert_called_once_with(media, selected=selected, private_root=root,
                                             direct_ranges=False, multilingual=True)
                # Manual intent never needs or probes the external NO_SOURCE receipt.
                proof.reset_mock()
                proof.return_value = False
                self.assertEqual(catalog.read_embedded(media, fp, selected,
                    manual_embedded=True).cues, saved.cues)
                self.assertEqual(catalog.capture_embedded(media, fp, selected, reader,
                    manual_embedded=True), saved)
                step.assert_called_with(media, selected=selected, private_root=root,
                                        direct_ranges=True, multilingual=True, allow_pgs=True,
                                        manual_text_index=True)
                proof.assert_not_called()
                with self.assertRaisesRegex(SubtitleApiError, "SELECTION_INVALID"):
                    catalog.read_embedded(media, fp, TorrServerSelectedFile(2, "Synthetic.mkv", 1000),
                                          manual_embedded=True)

