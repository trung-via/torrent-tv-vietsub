"""Synthetic PC↔TV activation: no Brain search, network bind, or provider call."""
from __future__ import annotations
import hashlib
import hmac
import json
import ssl
from dataclasses import replace
import unittest
from unittest import mock

from assumed_source_handoff import AssumedEnglishSubtitle
from paired_activation import (
    AuthenticatedProgressiveSource,PairedActivation,
    activation_request_mac,activation_response_mac,
    variant_activation_request_mac,variant_activation_response_mac,
    create_paired_server,derive_session_secret,make_paired_handler,
)
from lan_revision_feed import SessionRevisionFeed
from verified_vietsub_ready import VerifiedVietsubReady

MEDIA="media."+"a"*64
OTHER="media."+"b"*64
MASTER=b"synthetic-pairing-device-key-32x"
assert len(MASTER)==32


def src():
    return b"1\n00:00:01,000 --> 00:00:01,850\nSynthetic English\n"


class PCActivationTests(unittest.TestCase):
    def test_v2_vi_option_is_separate_signed_session_and_never_auto_selected(self):
        vi = b"1\n00:00:01,000 --> 00:00:01,850\nSynthetic Vietnamese\n"
        calls = []
        def factory(key, variant):
            calls.append((key, variant))
            return VerifiedVietsubReady.from_verified_bytes(
                media_key=key, source_language="vi",
                source_bytes=vi, vietsub_bytes=vi)
        gateway = PairedActivation(
            device_secret=MASTER, supplied={},
            authenticated_variant_factory=factory,
        )
        nonce = "8" * 32
        request = {"schema": "TTV-P4-ACTIVATE-V2", "media_key": MEDIA,
                   "nonce": nonce, "variant": "downloaded_vi",
                   "auth": variant_activation_request_mac(MASTER, MEDIA, nonce, "downloaded_vi")}
        tampered = dict(request, auth=activation_request_mac(MASTER, MEDIA, nonce))
        with self.assertRaisesRegex(ValueError, "AUTH_INVALID"):
            gateway.activate(tampered)
        self.assertEqual(calls, [])
        reply = gateway.activate(request)
        self.assertEqual(reply["schema"], "TTV-P4-ACTIVATED-V2")
        self.assertEqual(reply["variant"], "downloaded_vi")
        self.assertEqual(reply["auth"], variant_activation_response_mac(
            MASTER, MEDIA, nonce, reply["session_id"], reply["source_sha256"],
            "downloaded_vi"))
        self.assertEqual(gateway.feed_for(reply["session_id"]).latest() is not None, True)
        self.assertEqual(calls, [(MEDIA, "downloaded_vi")])
        with self.assertRaisesRegex(ValueError, "REPLAY"):
            gateway.activate(request)
        with self.assertRaisesRegex(ValueError, "SCHEMA_INVALID"):
            gateway.activate(dict(request, variant="ai_en"))

    def setUp(self):
        self.handoff=AssumedEnglishSubtitle.from_supplied(
            media_key=MEDIA,fmt="srt",source_bytes=src())
        self.queued=[]
        self.controller=PairedActivation(
            device_secret=MASTER,supplied={MEDIA:self.handoff},
            on_activate=lambda feed,source:self.queued.append((feed,source)),
        )

    def request(self,media=MEDIA,nonce="1"*32,secret=MASTER):
        return {
            "schema":"TTV-P4-ACTIVATE-V1","media_key":media,
            "nonce":nonce,"auth":activation_request_mac(secret,media,nonce)
        }

    def test_one_device_pairing_authorizes_exact_film_only_and_derives_secret(self):
        response=self.controller.activate(self.request())
        self.assertEqual(response["schema"],"TTV-P4-ACTIVATED-V1")
        self.assertEqual(response["media_key"],MEDIA)
        self.assertEqual(response["source_sha256"],self.handoff.source_sha256)
        self.assertEqual(response["nonce"],"1"*32)
        self.assertEqual(response["auth"],activation_response_mac(
            MASTER,MEDIA,"1"*32,response["session_id"],self.handoff.source_sha256))
        self.assertEqual(len(self.queued),1)
        feed,source=self.queued[0]
        self.assertIs(self.controller.feed_for(response["session_id"]),feed)
        self.assertIs(source,self.handoff)
        session_key=derive_session_secret(
            MASTER,response["session_id"],MEDIA,self.handoff.source_sha256)
        self.assertEqual(len(session_key),32)
        self.assertIsInstance(feed,SessionRevisionFeed)
        self.assertNotEqual(session_key,MASTER)

    def test_presentation_header_negotiates_one_signed_offset_without_revision_rewrite(self):
        from io import BytesIO
        from paired_activation import presentation_activation_response_mac
        from progressive_handoff import ProgressiveSubtitleSession
        job = ProgressiveSubtitleSession(src(), "srt", MEDIA)
        window = job.next_window()
        revision = job.commit(window, {i: "Synthetic VI" for i in window.ids},
                              expected_version=0, source_sha256=job.source_sha256, media_key=MEDIA)
        reads = []
        offset = [-24023]
        def resolve():
            reads.append(1)
            return offset[0]
        gateway = PairedActivation(device_secret=MASTER, supplied={},
            authenticated_progressive_factory=lambda key: AuthenticatedProgressiveSource(
                key, job.source_sha256, lambda feed: feed.publish(revision), presentation_offset=resolve))
        old = gateway.activate(self.request())
        self.assertEqual(old["schema"], "TTV-P4-ACTIVATED-V1")
        self.assertEqual(reads, [])
        self.assertNotIn("presentation_offset_ms", old)
        cls = make_paired_handler(gateway)
        handler = object.__new__(cls)
        responses = []
        handler.send_response = responses.append
        handler.send_error = responses.append
        handler.send_header = lambda *_: None
        handler.end_headers = lambda: None
        handler.path = "/p4/activate"
        body = json.dumps(self.request(nonce="2"*32)).encode("ascii")
        handler.headers = {"Content-Type":"application/json", "Content-Length":str(len(body)),
                           "X-P4-Presentation-Offset":"v1"}
        handler.rfile, handler.wfile = BytesIO(body), BytesIO()
        handler.do_POST()
        new = json.loads(handler.wfile.getvalue())
        self.assertEqual(responses, [200])
        self.assertEqual(new["schema"], "TTV-P4-ACTIVATED-V3")
        self.assertEqual(new["presentation_offset_ms"], -24023)
        self.assertEqual(new["source_sha256"], old["source_sha256"])
        self.assertEqual(new["auth"], presentation_activation_response_mac(MASTER, MEDIA,
            "2"*32, new["session_id"], job.source_sha256, -24023))
        self.assertNotEqual(new["auth"], presentation_activation_response_mac(MASTER, MEDIA,
            "2"*32, new["session_id"], job.source_sha256, -24022))
        self.assertNotEqual(new["auth"], presentation_activation_response_mac(MASTER, OTHER,
            "2"*32, new["session_id"], job.source_sha256, -24023))
        a = json.loads(gateway.feed_for(old["session_id"]).latest())
        b = json.loads(gateway.feed_for(new["session_id"]).latest())
        self.assertEqual(a["payload_sha256"], b["payload_sha256"])
        self.assertEqual(reads, [1])
        with self.assertRaisesRegex(ValueError, "REPLAY"):
            gateway.activate(self.request(nonce="2"*32), presentation_offset=True)
        self.assertEqual(reads, [1])
        offset[0] = 30001
        unsupported = gateway.activate(self.request(nonce="3"*32), presentation_offset=True)
        self.assertEqual(unsupported["presentation_offset_ms"], 0)
        self.assertEqual(new["presentation_offset_ms"], -24023)  # existing session unchanged

    def test_reset_revokes_only_matching_media_sessions(self):
        other = AssumedEnglishSubtitle.from_supplied(
            media_key=OTHER, fmt="srt", source_bytes=src())
        gateway = PairedActivation(device_secret=MASTER,
            supplied={MEDIA:self.handoff, OTHER:other})
        a = gateway.activate(self.request())
        b = gateway.activate(self.request(media=OTHER, nonce="2"*32))
        gateway.invalidate_media(MEDIA)
        self.assertIsNone(gateway.feed_for(a["session_id"]))
        self.assertIsNotNone(gateway.feed_for(b["session_id"]))
        with self.assertRaisesRegex(ValueError, "REPLAY"):
            gateway.activate(self.request())

    def test_wrong_film_or_replay_or_tamper_rejected(self):
        bad=self.request()
        bad["auth"]="0"*64
        with self.assertRaisesRegex(ValueError,"AUTH_INVALID"):
            self.controller.activate(bad)
        with self.assertRaisesRegex(ValueError,"SOURCE_MISSING"):
            self.controller.activate(self.request(media=OTHER))
        response=self.controller.activate(self.request())
        with self.assertRaisesRegex(ValueError,"REPLAY"):
            self.controller.activate(self.request())
        invalid=self.request(nonce="3"*32)
        invalid["media_key"]=OTHER
        with self.assertRaisesRegex(ValueError,"AUTH_INVALID"):
            self.controller.activate(invalid)
        self.assertEqual(len(self.queued),1)

    def test_dev_mock_binds_first_authenticated_media_only_and_never_before_auth(self):
        calls=[]
        def fixture(media):
            calls.append(media)
            return AssumedEnglishSubtitle.from_supplied(
                media_key=media,fmt="srt",source_bytes=src())
        paired=PairedActivation(
            device_secret=MASTER,supplied={},
            authenticated_mock_source_factory=fixture)
        wrong=self.request(media=MEDIA,nonce="5"*32,secret=b"x"*32)
        with self.assertRaisesRegex(ValueError,"AUTH_INVALID"):
            paired.activate(wrong)
        self.assertEqual(calls,[])
        first=paired.activate(self.request(media=MEDIA,nonce="6"*32))
        self.assertEqual(first["media_key"],MEDIA)
        self.assertEqual(calls,[MEDIA])
        self.assertIsNotNone(paired.feed_for(first["session_id"]))
        # The first media remains locked for the whole process, even if
        # the second request carries a valid pairing HMAC.
        with self.assertRaisesRegex(ValueError,"P4_MOCK_ONE_MEDIA_ONLY"):
            paired.activate(self.request(media=OTHER,nonce="7"*32))
        self.assertEqual(calls,[MEDIA])
        with self.assertRaisesRegex(ValueError,"REPLAY"):
            paired.activate(self.request(media=MEDIA,nonce="6"*32))
        second=paired.activate(self.request(media=MEDIA,nonce="8"*32))
        self.assertEqual(second["media_key"],MEDIA)
        self.assertEqual(calls,[MEDIA])
        self.assertNotEqual(first["session_id"],second["session_id"])

    def test_dev_mock_factory_cannot_override_explicit_source(self):
        with self.assertRaisesRegex(ValueError,"MOCK_SOURCE_FACTORY_SCOPE_INVALID"):
            PairedActivation(
                device_secret=MASTER,supplied={MEDIA:self.handoff},
                authenticated_mock_source_factory=lambda _:self.handoff)
        with self.assertRaisesRegex(ValueError,"MOCK_SOURCE_FACTORY_SCOPE_INVALID"):
            PairedActivation(
                device_secret=MASTER,supplied={},
                authenticated_mock_source_factory="not callable")
        paired=PairedActivation(
            device_secret=MASTER,supplied={},
            authenticated_mock_source_factory=lambda _:self.handoff)
        # The returned handoff must be bound to authenticated media, not
        # an arbitrary fixture or another profile.
        with self.assertRaisesRegex(ValueError,"P4_MOCK_FACTORY_MEDIA_MISMATCH"):
            paired.activate(self.request(media=OTHER,nonce="9"*32))

    def test_assumed_english_source_activation_to_lean120_signed_feed(self):
        from assumed_source_handoff import translate_supplied_to_feed
        from lean120_api import ModelProfile
        from fake_antigravity_cli import FakeAntigravity
        fake_provider=FakeAntigravity(text_prefix="Câu thử nghiệm")
        def start_translation(feed,source):
            translate_supplied_to_feed(
                source,ModelProfile("antigravity","gemini-4-hydrogen-high","high"),
                feed=feed,glossary={},runner=fake_provider)
        paired=PairedActivation(
            device_secret=MASTER,supplied={MEDIA:self.handoff},
            on_activate=start_translation)
        reply=paired.activate(self.request(nonce="4"*32))
        self.assertEqual(fake_provider.calls,[(1,)])
        feed=paired.feed_for(reply["session_id"])
        wire=json.loads(feed.latest())
        self.assertEqual(wire["version"],1)
        self.assertEqual(wire["translated_count"],1)
        self.assertEqual(wire["media_key"],MEDIA)
        self.assertEqual(wire["source_sha256"],self.handoff.source_sha256)
        key=derive_session_secret(
            MASTER,reply["session_id"],MEDIA,self.handoff.source_sha256)
        nonce="5"*32
        tag=hmac.new(key,
            ("TTV-P4-LAN-READ-V1\n"+reply["session_id"]+"\n"+nonce).encode("ascii"),
            hashlib.sha256).hexdigest()
        self.assertTrue(feed.authorize_read(nonce,tag))
        self.assertFalse(feed.authorize_read(nonce,tag))

    def test_no_finder_or_server_or_paid_api_on_import(self):
        ctx=mock.Mock(
            protocol=ssl.PROTOCOL_TLS_SERVER,
            minimum_version=ssl.TLSVersion.TLSv1_2)
        with mock.patch("paired_activation.HTTPServer") as srv:
            plain_socket=srv.return_value.socket
            create_paired_server(self.controller,host="192.168.1.15",
                                 port=19009,tls_context=ctx)
            self.assertEqual(srv.call_args.args[0],("192.168.1.15",19009))
            ctx.wrap_socket.assert_called_once_with(plain_socket,server_side=True)
        for ip in ("0.0.0.0","8.8.8.8","localhost"):
            with self.subTest(ip=ip),self.assertRaises(ValueError):
                create_paired_server(self.controller,host=ip,port=19009,
                                     tls_context=ctx)
        with self.assertRaises(ValueError):
            create_paired_server(self.controller,host="192.168.1.15",
                                 port=80,tls_context=ctx)
        with self.assertRaisesRegex(ValueError,"TLS_CONTEXT_REQUIRED"):
            create_paired_server(self.controller,host="192.168.1.15",
                                 port=19009,tls_context=None)
        ctx.minimum_version=ssl.TLSVersion.TLSv1_1
        with self.assertRaisesRegex(ValueError,"TLS_CONTEXT_REQUIRED"):
            create_paired_server(self.controller,host="192.168.1.15",
                                 port=19009,tls_context=ctx)
        self.assertFalse(self.queued)

    def test_activation_http_contract_and_signed_reader(self):
        events=[]
        cls=make_paired_handler(self.controller,on_event=events.append)
        handler=object.__new__(cls)
        from io import BytesIO
        responses=[];headers=[];outputs=[]
        handler.send_response=lambda n:responses.append(n)
        handler.send_header=lambda k,v:headers.append((k,v))
        handler.end_headers=lambda:None
        handler.send_error=lambda n:responses.append(n)
        class Sink:
            def write(self,b):outputs.append(b)
        handler.wfile=Sink()
        r=json.dumps(self.request()).encode("ascii")
        handler.path="/p4/activate"
        handler.headers={"Content-Type":"application/json","Content-Length":str(len(r))}
        handler.rfile=BytesIO(r)
        handler.do_POST()
        self.assertEqual(responses[-1],200)
        reply=json.loads(outputs[-1])
        sid=reply["session_id"]
        handler.path="/p4/revision/"+sid
        handler.headers={}
        handler.do_GET()
        self.assertEqual(responses[-1],401)
        nonce="2"*32
        secret=derive_session_secret(MASTER,sid,MEDIA,self.handoff.source_sha256)
        handler.headers={
            "X-P4-Nonce":nonce,
            "X-P4-Authorization":hmac.new(
                secret,("TTV-P4-LAN-READ-V1\n"+sid+"\n"+nonce).encode("ascii"),
                hashlib.sha256).hexdigest(),
        }
        handler.do_GET()
        self.assertEqual(responses[-1],204)
        handler.do_GET()
        self.assertEqual(responses[-1],401)
        self.assertEqual(events,["P4_ACTIVATE_HTTP_200",
                                 "P4_REVISION_HTTP_204"])

    def test_applied_cursor_only_suppresses_exact_current_offer(self):
        from io import BytesIO
        from progressive_handoff import ProgressiveSubtitleSession
        reply = self.controller.activate(self.request())
        sid = reply["session_id"]
        feed = self.controller.feed_for(sid)
        job = ProgressiveSubtitleSession(src(), "srt", MEDIA)
        window = job.next_window()
        rev = job.commit(window, {i: "Synthetic translated cue" for i in window.ids},
                         expected_version=0, source_sha256=job.source_sha256,
                         media_key=MEDIA)
        feed.publish(rev)
        cls = make_paired_handler(self.controller)
        handler = object.__new__(cls)
        responses = []
        handler.send_response = responses.append
        handler.send_error = responses.append
        handler.send_header = lambda *_: None
        handler.end_headers = lambda: None
        handler.path = "/p4/revision/" + sid
        secret = derive_session_secret(MASTER, sid, MEDIA, self.handoff.source_sha256)
        def get(n, cursor=None, valid=True):
            nonce = format(n, "032x")
            handler.headers = {
                "X-P4-Nonce": nonce,
                "X-P4-Authorization": hmac.new(secret,
                    ("TTV-P4-LAN-READ-V1\n" + sid + "\n" + nonce).encode("ascii"),
                    hashlib.sha256).hexdigest() if valid else "0"*64,
            }
            if cursor is not None:
                handler.headers["X-P4-Applied-Revision"] = cursor
            handler.wfile = BytesIO()
            handler.do_GET()
            return responses[-1], handler.wfile.getvalue()
        exact = f"{rev.version}:{rev.sha256}"
        wire = feed.latest()
        self.assertEqual(get(1), (200, wire))  # old clients and failed import
        self.assertEqual(get(2, exact), (204, b""))
        self.assertEqual(get(3, f"0:{rev.sha256}"), (200, wire))
        self.assertEqual(get(4, f"{rev.version}:" + "f"*64), (200, wire))
        self.assertEqual(get(5, "malformed"), (200, wire))
        self.assertEqual(get(6, exact, False), (401, b""))
        self.assertEqual(get(2, exact), (401, b""))  # nonce replay still rejected
        self.assertEqual(get(7), (200, wire))  # no server-side sticky ACK

    def test_activation_403_emits_only_fixed_private_reason(self):
        from io import BytesIO
        events=[]
        cls=make_paired_handler(self.controller,on_event=events.append)
        handler=object.__new__(cls)
        responses=[]
        handler.send_error=lambda n:responses.append(n)
        bad=self.request()
        bad["auth"]="0"*64
        body=json.dumps(bad).encode("ascii")
        handler.path="/p4/activate"
        handler.headers={"Content-Type":"application/json",
                         "Content-Length":str(len(body))}
        handler.rfile=BytesIO(body)
        handler.do_POST()
        self.assertEqual(responses,[403])
        self.assertEqual(events,["P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID"])

    def test_signed_progressive_get_rechecks_live_consent(self):
        from io import BytesIO
        allowed=[True]
        def refresh():
            if not allowed[0]:
                raise ValueError("TV_OFF")
        gateway=PairedActivation(
            device_secret=MASTER,supplied={},
            authenticated_progressive_factory=lambda _media:
                AuthenticatedProgressiveSource(
                    MEDIA,self.handoff.source_sha256,lambda _feed:None,
                    refresh=refresh))
        reply=gateway.activate(self.request())
        events=[]
        cls=make_paired_handler(gateway,on_event=events.append)
        handler=object.__new__(cls)
        replies=[]
        handler.send_response=lambda code:replies.append(code)
        handler.send_error=lambda code:replies.append(code)
        handler.send_header=lambda *_:None
        handler.end_headers=lambda:None
        handler.wfile=BytesIO()
        handler.path="/p4/revision/"+reply["session_id"]
        secret=derive_session_secret(
            MASTER,reply["session_id"],MEDIA,self.handoff.source_sha256)
        def headers(nonce):
            return {"X-P4-Nonce":nonce,
                    "X-P4-Authorization":hmac.new(
                        secret,("TTV-P4-LAN-READ-V1\n"+reply["session_id"]+
                                "\n"+nonce).encode("ascii"),hashlib.sha256).hexdigest()}
        handler.headers=headers("a"*32)
        handler.do_GET()
        self.assertEqual(replies[-1],204)
        allowed[0]=False
        handler.headers=headers("b"*32)
        handler.do_GET()
        self.assertEqual(replies[-1],403)
        self.assertEqual(events,["P4_REVISION_HTTP_204",
                                 "P4_REVISION_CURRENT_SOURCE_HOLD"])


if __name__=="__main__":unittest.main()
