Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
from urllib.request import Request,build_opener,ProxyHandler,HTTPRedirectHandler
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
out=dict(health="UNVERIFIED",modules=0,event="NONE",mode="NONE",age=-1,claim=0,reason="NONE",capture="NONE",trace="NONE",source_cues=-1,vi_cues=-1,ffp="NOT_RUN",en_text=0,other_text=0,unknown_text=0,bitmap=0,ass=0,vi_text=0,container="UNKNOWN",p4_200=0,lang="UNKNOWN",bitmap_codec="NONE",bitmap_lang="UNKNOWN",tesseract="MISSING",ffmpeg="MISSING",pyav="MISSING",sample="NOT_RUN",sample_ms=-1,sample_bytes=0,sample_cues=0,sample_first_ms=-1,sample_last_ms=-1,decode_ms=-1,index_state="NOT_RUN",index_points=0,index_ms=-1,index_first_ms=-1,index_last_ms=-1,index_samples=0,index_groups=0,index_simple=0,index_duration=0,index_visible=0,index_clear=0,index_end=0,index_epoch=0,index_compression="NONE",index_decoded=0,index_raw_invalid=0,index_pts_match=0,index_first_kind="NONE")
def read(p,cap=8192):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
class NR(HTTPRedirectHandler):
    def redirect_request(self,*args):return None
def main():
    import shutil,importlib.util
    out["tesseract"]="AVAILABLE" if shutil.which("tesseract") or (pathlib.Path(os.environ.get("ProgramFiles","C:/Program Files"))/"Tesseract-OCR"/"tesseract.exe").is_file() else "MISSING"
    out["ffmpeg"]="AVAILABLE" if shutil.which("ffmpeg") else "MISSING"
    out["pyav"]="AVAILABLE" if importlib.util.find_spec("av") else "MISSING"
    recipe=[["p2-aisub/assumed_source_handoff.py","0265677f480b3da3e9216163dbc586f4478c4ff7"],["p2-aisub/translator_gateway.py","8263f1fb7f6857c6f8a0b6715ac085cd06011ad6"],["p2-sub-discovery/automatic_vietsub_flow.py","5bbcde4b273ce1b5257dd5e233aeeaaac780ae66"],["p2-sub-discovery/dual_subtitle_catalog.py","1411d5ed69c82608f9c2d855b1a078fe70f9c6ee"],["p2-sub-discovery/owner_embedded_smart_seek.py","a715d3fa7efc323aa8d94ca089c9142d42ea7ce6"],["p2-sub-discovery/owner_torrserver_embedded_en.py","c1b02fef2463b80a74fb9d84b6bdceac6d455be7"],["p2-sub-discovery/owner_torrserver_ffp_tracks.py","1f059566674602973680e7e74230df929a8bc824"]]
    for rel,expected in recipe:
        p=root/"app"/"poc"/rel
        b=p.read_text(encoding="utf-8-sig").encode("utf-8")
        out["modules"]+=int(hashlib.sha1(("blob %d\0"%len(b)).encode()+b).hexdigest()==expected)
    h=read(root/"agent-health.json")
    if h.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:return
    out["health"]="READY_FRESH"
    log=root/"diagnostics"/"owner-full.log"
    with log.open("rb") as f:
        size=f.seek(0,2);off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    ls=ls[starts[-1]+1:];out["trace"]="CURRENT_PID"
    hits=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".blocked",".review",".done"):continue
        try:
            e=read(p);a=e.get("authorized_selection",{});eid=e.get("event_id","");fp=e.get("source_fingerprint","")
            if e.get("schema")!="TTV-OWNER-VIDEO-EVENT-V4" or p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{32}",eid) or a.get("source_mode") not in ("embedded","f3","auto"):continue
            if not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",a.get("torrent_hash","")) or type(a.get("file_index")) is not int or not 0<=a["file_index"]<4096:continue
            if hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"].lower(),str(a["file_index"]))).encode()).hexdigest()!=fp:continue
            hits.append((p.stat().st_mtime,p,e,a))
        except Exception:continue
    if not hits:return
    t,p,e,a=max(hits,key=lambda x:x[0]);eid=e["event_id"];fp=e["source_fingerprint"];session=e.get("tv_session_id")
    out.update(event={".json":"PENDING",".blocked":"BLOCKED",".review":"REVIEW",".done":"DONE"}[p.suffix],mode=a["source_mode"].upper(),age=max(0,round(time.time()-t)),claim=int((p.parent/("claim-"+eid)).exists()),container="MKV" if e.get("selected_video_filename","").lower().endswith(".mkv") else "OTHER")
    for i,l in enumerate(ls):
        if not l.startswith("OWNER_FULL_TRACE "):continue
        try:
            k,ctx=l.split(" ",2)[1:];v=ast.literal_eval(ctx)
            if v.get("event_id")!=eid:continue
            if v.get("source_fingerprint",fp)!=fp or v.get("tv_session_id",session)!=session:continue
            if k=="'P2_EVENT_CLAIMED'":out["trace"]="EVENT_CLAIMED"
            if k=="'P2_EMBEDDED_CAPTURE'":
                code=v.get("reason","")
                if re.fullmatch(r"SMART_SEEK_[A-Z0-9_]{1,80}",code):out["capture"]=code
                out["source_cues"]=int(v.get("en",-1));out["vi_cues"]=int(v.get("vi",-1))
            if k in ("'P2_EVENT_BLOCKED'","'P2_PREPROVIDER_TRANSIENT'"):
                out["trace"]="EVENT_BLOCKED" if "BLOCKED" in k else "EVENT_DEFERRED"
                for z in ls[i+1:i+100]:
                    if z.startswith("OWNER_FULL_TRACE "):break
                    m=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*): ((?:SMART_SEEK|EMBEDDED_EN|AUTO_LEAN120|LEAN120|P4|V3|DUAL|AGY|OWNER_BRIDGE|AUTO|ASSUMED_SOURCE)_[A-Z0-9_]{1,80}|INVALID_VINT|TRUNCATED_EBML)",z.strip())
                    if m:out["reason"]=m.group(1)
            if k=="'P2_EVENT_FINISHED'":out["trace"]="EVENT_FINISHED"
        except Exception:continue
    # P4 counter is PID scoped, not proof of delivery for the selected event.
    out["p4_200"]=sum("P4_DELIVERY_STATUS" in l and "'code': 'P4_REVISION_HTTP_200'" in l for l in ls)
    try:
        pol=read(root/"p3-p4-policy.json")
        port=pol["torrserver_port"]
        if type(port) is not int or not 1024<=port<=65535 or pol["profile_id"]!=a["server_id"]:return
        url="http://127.0.0.1:"+str(port)+"/ffp/"+a["torrent_hash"]+"/"+str(a["file_index"])
        with build_opener(ProxyHandler({}),NR()).open(Request(url,headers={"Accept":"application/json"}),timeout=5) as f:
            b=f.read(65537)
        if len(b)>65536:raise ValueError("SIZE")
        streams=json.loads(b)["streams"];out["ffp"]="OK"
        pgs=[]
        for tr in streams:
            if tr.get("codec_type")!="subtitle":continue
            codec=tr.get("codec_name");tag=str(tr.get("tags",{}).get("language","und")).lower().split("-")[0]
            if codec in ("hdmv_pgs_subtitle","dvd_subtitle","dvb_subtitle","xsub"):
                out["bitmap"]+=1
                if codec=="hdmv_pgs_subtitle" and tag=="jpn" and type(tr.get("index")) is int:pgs.append(tr["index"])
                out["bitmap_codec"]=codec.upper() if out["bitmap"]==1 else "MULTIPLE"
                out["bitmap_lang"]=tag.upper() if re.fullmatch("[a-z]{2,3}",tag) else "UNKNOWN"
                continue
            if codec in ("ass","ssa"):out["ass"]+=1
            if codec not in ("subrip","text","ass","ssa","webvtt","mov_text"):continue
            key="en_text" if tag in ("en","eng","english") else "vi_text" if tag in ("vi","vie","vn") else "unknown_text" if tag in ("","und","mul") else "other_text"
            out[key]+=1
            if key=="other_text" and re.fullmatch("[a-z]{2,3}",tag):out["lang"]=tag.upper()
        if out["event"]!="BLOCKED" or out["mode"]!="EMBEDDED" or out["reason"]!="SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND" or len(pgs)!=1 or out["modules"]!=7:return
        started=time.monotonic()
        try:
            for name in ("p2-aisub","p2-sub-discovery"):sys.path.insert(0,str(root/"app"/"poc"/name))
            import owner_embedded_smart_seek as s
            base="http://127.0.0.1:"+str(port)
            th=a["torrent_hash"].lower();idx=a["file_index"]
            doc=s._post(base,"/torrents",{"action":"get","hash":th},s.MAX_INDEX)
            rows=[f for f in doc.get("file_stats",[]) if f.get("id")==idx]
            if len(rows)!=1 or rows[0]["path"].rsplit("/",1)[-1]!=e["selected_video_filename"]:raise s.SmartSeekUnavailable("SMART_SEEK_MEDIA_CHANGED")
            row=rows[0];size=row["length"]
            total=s.selected_file_layout(doc,th,idx,row["path"],size,defer_missing=True)
            def cache():
                c=s._post(base,"/cache",{"action":"get","hash":th},8*1024*1024)
                if s.selected_file_layout(c["Torrent"],th,idx,row["path"],size,defer_missing=True)!=total:raise s.SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_CHANGED")
                return c
            reader=s.WarmRangeReader(size=size,torrent_hash=th,torrent_size=total,stream_buffer=s.STREAM_BUFFER,source_fingerprint=fp,direct_ranges=True,cache_fetch=cache,range_fetch=lambda lo,hi:s._range(base,th,idx,size,lo,hi))
            encoding={}
            def select(raw,**kw):
                choices=[]
                for ident,value,_ in s.children(raw):
                    if ident!=0xAE:continue
                    f=s.fields(value)
                    if s.number(f.get(0x83,b"\0"))==17 and f.get(0x86)==b"S_HDMV/PGS" and s._source_language(f.get(0x22B59D,f.get(0x22B59C,b"und")))=="ja":
                        choices.append(s.number(f[0xD7]))
                        if 0x6D80 in f:
                            enc=[s.fields(b) for i,b,_ in s.children(f[0x6D80]) if i==0x6240]
                            if len(enc)!=1 or s.number(enc[0].get(0x5033,b"\0"))!=0 or s.number(enc[0].get(0x5032,b"\1"))!=1 or 0x5034 not in enc[0]:raise s.SmartSeekUnavailable("SMART_SEEK_PGS_ENCODING_UNSUPPORTED")
                            comp=s.fields(enc[0][0x5034])
                            encoding["algo"]=s.number(comp.get(0x4254,b"\0"))
                            encoding["settings"]=comp.get(0x4255,b"")
                            out["index_compression"]={0:"ZLIB",3:"HEADER_STRIP"}.get(encoding["algo"],"OTHER")
                if len(choices)!=1:raise s.SmartSeekUnavailable("SMART_SEEK_PGS_TRACK_UNVERIFIED")
                return choices[0],"ja"
            # Diagnostic override in this disposable process only, no writes to Owner source.
            s._select_track=select
            ix=s.read_index(reader,multilingual=True)
            out.update(index_points=len(ix.points),index_first_ms=round(ix.points[0][0]*ix.scale/1000000),index_last_ms=round(ix.points[-1][0]*ix.scale/1000000),index_state="INDEX_READ")
            for ct,co,rel in ix.points[:32]:
                eid,q,n=reader.header(ix.segment+co)
                if eid!=0x1F43B675:raise s.SmartSeekUnavailable("SMART_SEEK_CLUSTER_INVALID")
                end=s._end(q,n,ix.segment_end)
                ident,bq,bn=reader.header(q+rel)
                duration=False
                if ident==0xA0:
                    out["index_groups"]+=1
                    fields=s.fields(reader.payload(bq,bn,262144))
                    block=fields.get(0xA1,b"")
                    duration=0x9B in fields
                elif ident==0xA3:
                    out["index_simple"]+=1
                    block=reader.payload(bq,bn,262144)
                else:raise s.SmartSeekUnavailable("SMART_SEEK_PGS_BLOCK_UNSUPPORTED")
                track,width=s.vint(block,0,size=True)
                if track!=ix.track or len(block)<width+3 or block[width+2]&6:raise s.SmartSeekUnavailable("SMART_SEEK_BLOCK_INVALID")
                out["index_samples"]+=1;out["index_duration"]+=int(duration)
                body=block[width+3:]
                if encoding.get("algo")==0:
                    import zlib
                    dec=zlib.decompressobj()
                    body=dec.decompress(body,262145)
                    if len(body)>262144 or not dec.eof or dec.unused_data or dec.unconsumed_tail:raise s.SmartSeekUnavailable("SMART_SEEK_PGS_ZLIB_INVALID")
                elif encoding.get("algo")==3:
                    body=encoding["settings"]+body
                elif encoding:
                    raise s.SmartSeekUnavailable("SMART_SEEK_PGS_ENCODING_UNSUPPORTED")
                out["index_decoded"]+=1
                if out["index_first_kind"]=="NONE" and body:out["index_first_kind"]="KIND_%02X"%body[0]
                pos=0
                while pos<len(body):
                    if pos+3>len(body):raise s.SmartSeekUnavailable("SMART_SEEK_PGS_SEGMENT_INVALID")
                    kind=body[pos];n=int.from_bytes(body[pos+1:pos+3],"big");stop=pos+3+n
                    if stop>len(body):raise s.SmartSeekUnavailable("SMART_SEEK_PGS_SEGMENT_INVALID")
                    data=body[pos+3:stop]
                    if kind==0x16 and len(data)>=11:
                        out["index_visible"]+=int(bool(data[10]));out["index_clear"]+=int(not data[10]);out["index_epoch"]+=int(data[7]==0x80)
                    if kind==0x80:out["index_end"]+=1
                    pos=stop
            out["index_state"]="INDEX_SAMPLE_READ"
        except Exception as exc:
            code=getattr(exc,"code",None)
            out["index_state"]=code if isinstance(code,str) and re.fullmatch(r"SMART_SEEK_[A-Z0-9_]{1,80}",code) else "INDEX_READ_UNAVAILABLE"
        out["index_ms"]=round((time.monotonic()-started)*1000)
    except Exception:out["ffp"]="UNAVAILABLE"
try:main()
except Exception:out["trace"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'MULTISUB_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-MULTISUB-LIVE-RCA-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\multisub-live-rca-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'MULTISUB_LIVE_RCA_READ_COMPLETE'
