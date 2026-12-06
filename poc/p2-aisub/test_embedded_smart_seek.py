"""EF-R05B new pure offline reader boundaries. No real torrent or provider."""
from pathlib import Path
import sys
import unittest
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "p2-sub-discovery"))
from owner_embedded_smart_seek import (
    SmartSeekUnavailable, WarmRangeReader, single_file_layout, capture,
    EmbeddedCapture, load_capture, save_capture,
)

H = "a" * 40


def elem(tag, body):
    ident = tag.to_bytes((tag.bit_length() + 7) // 8, "big")
    width = next(w for w in range(1, 9) if len(body) < (1 << (7*w)) - 1)
    return ident + ((1 << (7*width)) | len(body)).to_bytes(width, "big") + body


def integer(tag, n, width=4):
    return elem(tag, n.to_bytes(width, "big"))


def fixture():
    info = elem(0x1549A966, integer(0x2AD7B1, 1000000))
    track = elem(0xAE, integer(0xD7, 7) + integer(0x83, 17)
                 + elem(0x86, b"S_TEXT/UTF8") + elem(0x22B59C, b"eng"))
    tracks = elem(0x1654AE6B, track)
    def seek(at):
        return elem(0x114D9B74, elem(0x4DBB, elem(0x53AB, bytes.fromhex("1c53bb6b"))
                                      + integer(0x53AC, at)))
    clusters = []
    times = []
    for i in range(3):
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
        for (ct, rel), co in zip(times, offsets)))
    return elem(0x1A45DFA3, b"") + elem(0x18538067, seek(at) + info + tracks + b"".join(clusters) + index)


class EmbeddedSmartSeekTests(unittest.TestCase):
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

    def test_path_sorted_file_stats_is_not_piece_offset(self):
        doc={"hash":H,"torrent_size":100,
             "file_stats":[{"id":1,"path":"b.mkv","length":100}]}
        self.assertEqual(single_file_layout(doc,H,1,"b.mkv",100),0)
        doc["file_stats"].append({"id":2,"path":"a.mkv","length":10})
        with self.assertRaisesRegex(SmartSeekUnavailable,"PIECE_MAPPING_UNVERIFIED"):
            single_file_layout(doc,H,1,"b.mkv",100)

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

