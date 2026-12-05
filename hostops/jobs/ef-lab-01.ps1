$ErrorActionPreference='Stop'
$py=Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { $py=Get-Command py -ErrorAction SilentlyContinue }
$ff=Get-Command ffmpeg -ErrorAction SilentlyContinue
$fp=Get-Command ffprobe -ErrorAction SilentlyContinue
Write-Host ('EF_INVENTORY='+(@{utc=[DateTime]::UtcNow.ToString('o');runner=$env:RUNNER_NAME;python=[bool]$py;ffmpeg=[bool]$ff;ffprobe=[bool]$fp;ownerTask=(Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty State)}|ConvertTo-Json -Compress))
if (-not $py -or -not $ff) { Write-Host 'EF_LAB_PARTIAL=TOOLS_UNAVAILABLE'; exit 0 }
$ports=@(Get-Process -ErrorAction SilentlyContinue | Where-Object {$_.ProcessName -like '*TorrServer*'} | ForEach-Object { $procId=$_.Id; Get-NetTCPConnection -State Listen -OwningProcess $procId -ErrorAction SilentlyContinue | Where-Object {$_.LocalAddress -in @('127.0.0.1','0.0.0.0','::','::1')} | Select-Object -ExpandProperty LocalPort } | Sort-Object -Unique)
$portsArg=($ports -join ',')
if (-not $portsArg) { $portsArg='none' }
$lab=Join-Path $env:RUNNER_TEMP ('ef-lab-01-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $lab | Out-Null
try {
$script=@'
import sys, os, time, re, json, subprocess, threading, http.server, urllib.request, urllib.error, hashlib, pathlib
FF=sys.argv[1]; PORTS=sys.argv[2]; ROOT=pathlib.Path(sys.argv[3]); CAP=64*1024*1024; LIMIT=25
def report(key, obj): print(key+"="+json.dumps(obj,separators=(",",":"),default=str),flush=True)
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw): return None
OP=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
def req(url,body=None,headers=None,timeout=3):
    h=dict(headers or {})
    if body is not None: h["Content-Type"]="application/json"
    return OP.open(urllib.request.Request(url,data=None if body is None else json.dumps(body).encode(),headers=h),timeout=timeout)
def obj(url,body=None):
    with req(url,body) as f:
        b=f.read(8*1024*1024+1)
        if len(b)>8*1024*1024: raise ValueError("META_CAP")
        return json.loads(b)
def safe_obj(*a):
    try: return obj(*a)
    except Exception: return None
def version(exe):
    try: return subprocess.check_output([exe,"-version"],stderr=subprocess.DEVNULL,timeout=5).decode(errors="replace").splitlines()[0][:180]
    except Exception: return None
def counter(t):
    if not isinstance(t,dict): return {}
    return {k:t[k] for k in ("bytes_read","bytes_read_data","bytes_read_useful_data","pieces_dirtied_good","loaded_size","download_speed") if isinstance(t.get(k),(int,float))}
def cache_summary(c):
    if not isinstance(c,dict): return {}
    return {**{k:c[k] for k in ("Capacity","Filled","PiecesLength","PiecesCount") if isinstance(c.get(k),int)},
            "readers":len(c["Readers"]) if isinstance(c.get("Readers"),list) else None,
            "complete_cached_pieces":sum(isinstance(v,dict) and v.get("Completed") is True for v in c["Pieces"].values()) if isinstance(c.get("Pieces"),dict) else None}
def snapshot(base,h):
    return {"torrent":counter(safe_obj(base+"/torrents",{"action":"get","hash":h})), "cache":cache_summary(safe_obj(base+"/cache",{"action":"get","hash":h}))}
def delta(a,b):
    return {k:b["torrent"][k]-v for k,v in a["torrent"].items() if k in b["torrent"] and k in ("bytes_read","bytes_read_data","bytes_read_useful_data","pieces_dirtied_good") and b["torrent"][k]>=v}
def tstamp(s):
    h,m,sec,ms=map(int,re.split("[:,]",s)); return ((h*60+m)*60+sec)*1000+ms
def digest(cues):
    return hashlib.sha256(json.dumps(cues,ensure_ascii=False,separators=(",",":")).encode()).hexdigest()
class Reader:
    def __init__(self,url,size,local=None):
        self.url=url; self.size=size; self.local=local; self.start=time.monotonic(); self.bytes=0; self.ranges=[]; self.blocks={}; self.lock=threading.Lock(); self.stop=False
    def check(self,n=0):
        if self.stop or time.monotonic()-self.start>LIMIT or self.bytes+n>CAP: raise ValueError("LAB_BUDGET")
    def chunks(self,a,b):
        self.check()
        if self.local:
            with open(self.local,"rb") as f:
                f.seek(a); remain=b-a+1
                while remain:
                    self.check(); data=f.read(min(65536,remain,CAP-self.bytes))
                    if not data: raise ValueError("SHORT_READ")
                    with self.lock: self.bytes+=len(data);self.ranges.append((a,a+len(data)-1))
                    a+=len(data);remain-=len(data);yield data
            return
        with req(self.url,headers={"Range":f"bytes={a}-{b}","Accept-Encoding":"identity"},timeout=4) as f:
            expected=f"bytes {a}-{b}/{self.size}"
            if f.status!=206 or f.headers.get("Content-Range")!=expected: raise ValueError("RANGE_NOT_EXACT")
            remain=b-a+1
            while remain:
                self.check(); data=f.read(min(65536,remain,CAP-self.bytes))
                if not data: raise ValueError("SHORT_READ")
                with self.lock: self.bytes+=len(data);self.ranges.append((a,a+len(data)-1))
                a+=len(data);remain-=len(data);yield data
    def read(self,a,n):
        if a<0 or n<0 or a+n>self.size: raise ValueError("OFFSET_INVALID")
        out=bytearray()
        while n:
            k=a//65536*65536
            if k not in self.blocks:
                self.blocks[k]=b"".join(self.chunks(k,min(self.size-1,k+65535)))
            x=self.blocks[k][a-k:a-k+n]
            if not x: raise ValueError("SHORT_BLOCK")
            out+=x; a+=len(x);n-=len(x)
        return bytes(out)
    def metrics(self,piece=None,offset=None):
        p=None
        if piece and offset is not None:
            p=len({i for a,b in self.ranges for i in range((a+offset)//piece,(b+offset)//piece+1)})
        return {"http_or_local_payload_bytes":self.bytes,"read_chunks":len(self.ranges),"unique_piece_addresses_estimate":p,"elapsed_s":round(time.monotonic()-self.start,3)}
def ff_extract(reader,track,stop_at=None):
    cues=[]; times={}; err=None
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self,*a): pass
        def do_GET(self):
            if self.path!="/fixture.mkv": self.send_error(404);return
            m=re.fullmatch(r"bytes=(\d+)-(\d*)",self.headers.get("Range","bytes=0-"))
            if not m: self.send_error(416);return
            a=int(m[1]);b=min(reader.size-1,int(m[2]) if m[2] else reader.size-1)
            if a>b: self.send_error(416);return
            self.send_response(206 if "Range" in self.headers else 200)
            self.send_header("Content-Length",str(b-a+1));self.send_header("Accept-Ranges","bytes")
            if "Range" in self.headers: self.send_header("Content-Range",f"bytes {a}-{b}/{reader.size}")
            self.end_headers()
            try:
                for data in reader.chunks(a,b): self.wfile.write(data)
            except Exception: pass
    srv=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler);srv.daemon_threads=True
    th=threading.Thread(target=srv.serve_forever,daemon=True);th.start()
    p=None
    def collect():
        block=[]
        for raw in p.stdout:
            line=raw.decode("utf-8",errors="strict").rstrip("\r\n")
            if line: block.append(line);continue
            if len(block)>=3 and " --> " in block[1]:
                a,b=block[1].split(" --> ",1)
                cues.append((tstamp(a),tstamp(b),"\n".join(block[2:])))
                if len(cues) in (1,50,120): times[str(len(cues))]=round(time.monotonic()-reader.start,3)
                if stop_at and len(cues)>=stop_at: return
            block=[]
    try:
        p=subprocess.Popen([FF,"-nostdin","-hide_banner","-loglevel","error","-i",f"http://127.0.0.1:{srv.server_port}/fixture.mkv","-map",f"0:{track}","-vn","-an","-dn","-c:s","srt","-flush_packets","1","-f","srt","pipe:1"],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        collector=threading.Thread(target=collect,daemon=True);collector.start()
        while p.poll() is None and not (stop_at and len(cues)>=stop_at) and time.monotonic()-reader.start<LIMIT and reader.bytes<CAP: time.sleep(.05)
        intentional=bool(stop_at and len(cues)>=stop_at)
        if p.poll() is None: p.kill()
        p.wait(timeout=5);collector.join(2)
        state="TARGET_REACHED" if intentional else "COMPLETE" if p.returncode==0 and reader.bytes<CAP else "CENSORED_OR_FAILED"
    except Exception as e: state="FAILED_"+type(e).__name__
    finally:
        reader.stop=True
        if p and p.poll() is None: p.kill();p.wait()
        srv.shutdown();srv.server_close()
    return cues,{"status":state,"cues":len(cues),"latency_s":times,"cue_sha256":digest(cues)}
def vint(b,pos,strip=True):
    if pos>=len(b) or not b[pos]: raise ValueError("VINT_INVALID")
    n=9-b[pos].bit_length()
    if pos+n>len(b): raise ValueError("VINT_SHORT")
    v=int.from_bytes(b[pos:pos+n],"big")
    return (v&((1<<(7*n))-1) if strip else v),n
def elems(b):
    p=0
    while p<len(b):
        i,n=vint(b,p,False);s,m=vint(b,p+n);q=p+n+m
        if q+s>len(b): raise ValueError("ELEMENT_TRUNCATED")
        yield i,b[q:q+s];p=q+s
def vals(b): return dict(elems(b))
def u(b): return int.from_bytes(b,"big")
def hdr(reader,p):
    b=reader.read(p,min(12,reader.size-p));i,n=vint(b,0,False);s,m=vint(b,n);return i,p+n+m,s
def payload(reader,p,expected):
    i,q,s=hdr(reader,p)
    if i!=expected or s>8*1024*1024: raise ValueError("INDEX_INVALID_OR_LARGE")
    return reader.read(q,s)
def smart(reader):
    cues=[];times={};state="INDEX_UNVERIFIED"
    try:
        i,q,s=hdr(reader,0)
        if i!=0x1a45dfa3: raise ValueError("NOT_EBML")
        i,seg,s=hdr(reader,q+s)
        if i!=0x18538067: raise ValueError("NOT_SEGMENT")
        pos=seg; loc={}
        for _ in range(16):
            i,q,s=hdr(reader,pos)
            if i==0x114d9b74:
                for k,v in elems(reader.read(q,s)):
                    if k==0x4dbb:
                        z=vals(v);loc[u(z[0x53ab])]=seg+u(z[0x53ac])
            elif i in (0x1549a966,0x1654ae6b,0x1c53bb6b): loc[i]=pos
            if all(k in loc for k in (0x1549a966,0x1654ae6b,0x1c53bb6b)): break
            if i==0x1f43b675: break
            pos=q+s
        info=vals(payload(reader,loc[0x1549a966],0x1549a966));scale=u(info.get(0x2ad7b1,b"\x0f\x42\x40"))
        tracks=[]
        for i,b in elems(payload(reader,loc[0x1654ae6b],0x1654ae6b)):
            if i!=0xae: continue
            z=vals(b)
            if u(z.get(0x83,b"\x00"))==17 and z.get(0x86)==b"S_TEXT/UTF8" and z.get(0x22b59c,b"und").lower() in (b"eng",b"en",b"en-us",b"en-gb") and 0x6d80 not in z: tracks.append(u(z[0xd7]))
        if len(tracks)!=1: raise ValueError("EN_UTF8_TRACK_NOT_UNIQUE")
        indexed=[]
        for i,b in elems(payload(reader,loc[0x1c53bb6b],0x1c53bb6b)):
            if i!=0xbb: continue
            rows=list(elems(b));ts=next(u(v) for k,v in rows if k==0xb3)
            for k,v in rows:
                if k!=0xb7: continue
                z=vals(v)
                if u(z[0xf7])==tracks[0]:
                    if 0xf0 not in z: raise ValueError("CUE_RELATIVE_POSITION_MISSING")
                    indexed.append((ts,seg+u(z[0xf1]),u(z[0xf0]),u(z[0xb2]) if 0xb2 in z else None))
        if not indexed: raise ValueError("NO_SUBTITLE_CUE_INDEX")
        for ts,cl,rel,dur in sorted(indexed):
            i,cstart,sz=hdr(reader,cl)
            if i!=0x1f43b675: raise ValueError("CLUSTER_MISMATCH")
            i,bstart,n=hdr(reader,cstart+rel)
            if i!=0xa0 or n>1024*1024: raise ValueError("BLOCKGROUP_UNSUPPORTED")
            z=vals(reader.read(bstart,n));block=z[0xa1];tr,k=vint(block,0)
            if tr!=tracks[0] or len(block)<k+3 or block[k+2]&6: raise ValueError("TRACK_OR_LACING_MISMATCH")
            p=cstart;ct=None
            for _ in range(128):
                ci,cq,cs=hdr(reader,p)
                if ci==0xe7: ct=u(reader.read(cq,cs));break
                p=cq+cs
                if p>cstart+rel: break
            if ct is None or ct+int.from_bytes(block[k:k+2],"big",signed=True)!=ts: raise ValueError("TIMESTAMP_MISMATCH")
            bd=u(z[0x9b]) if 0x9b in z else dur
            if bd is None or (dur is not None and bd!=dur): raise ValueError("DURATION_UNVERIFIED")
            cues.append((round(ts*scale/1e6),round((ts+bd)*scale/1e6),block[k+3:].decode("utf-8").replace("\r\n","\n")))
            if len(cues) in (1,50,120): times[str(len(cues))]=round(time.monotonic()-reader.start,3)
        state="INDEX_READ_COMPLETE_NOT_COVERAGE_PROOF"
    except Exception as e:
        state=str(e) if isinstance(e,ValueError) and re.fullmatch("[A-Z_]+",str(e)) else "INDEX_UNSUPPORTED_"+type(e).__name__
    return cues,{"status":state,"cues":len(cues),"latency_s":times,"cue_sha256":digest(cues)}
def run_compare(label,url,size,track,base=None,h=None,piece=None,offset=None,local=None):
    outputs={}
    for method in ("full","progressive","smart"):
        before=snapshot(base,h) if base else {}
        reader=Reader(url,size,local)
        cues,m=smart(reader) if method=="smart" else ff_extract(reader,track,120 if method=="progressive" else None)
        after=snapshot(base,h) if base else {}
        outputs[method]=cues
        report("EF_METHOD",{"scope":label,"method":method,**m,**reader.metrics(piece,offset),"before":before,"after":after,"torrent_counter_delta":delta(before,after) if base else None})
    f=outputs["full"]; p=outputs["progressive"]; s=outputs["smart"]
    report("EF_COMPARE",{"scope":label,"full_cues":len(f),"progressive_cues":len(p),"smart_cues":len(s),"progressive_prefix_equal":bool(p) and len(p)<=len(f) and f[:len(p)]==p,"smart_prefix_equal":bool(s) and len(s)<=len(f) and f[:len(s)]==s,"smart_full_equal":bool(f) and f==s})
report("EF_TOOLS",{"python":sys.version.split()[0],"ffmpeg":version(FF),"ffprobe":version("ffprobe")})
# Live scope: only a uniquely identified already-working torrent with a single MKV;
# no add/start/remove/clear/TV command. Read budget per method is capped.
base=None;rows=None
for p in PORTS.split(","):
    if not p.isdecimal(): continue
    candidate="http://127.0.0.1:"+p
    found=safe_obj(candidate+"/torrents",{"action":"list"})
    if isinstance(found,list):
        if base is not None: base=None;rows=None;break
        base=candidate;rows=found
if base is None:
    report("EF_LIVE",{"status":"TORRSERVER_API_UNAVAILABLE_OR_AMBIGUOUS"})
else:
    ver=None
    try:
        with req(base+"/echo") as f: ver=f.read(128).decode(errors="replace").strip()
        if not re.fullmatch(r"[A-Za-z0-9 ._-]{1,100}",ver): ver=None
    except Exception: pass
    report("EF_SERVER",{"version_echo":ver,"library_count":len(rows)})
    candidates=[]
    for t in rows:
        if not isinstance(t,dict) or t.get("stat")!=3 or not re.fullmatch("[0-9a-fA-F]{40}|[0-9a-fA-F]{64}",str(t.get("hash",""))): continue
        files=t.get("file_stats")
        if not isinstance(files,list): continue
        mkv=[f for f in files if isinstance(f,dict) and str(f.get("path","")).lower().endswith(".mkv") and type(f.get("id")) is int and type(f.get("length")) is int and f["length"]>0]
        if len(mkv)==1: candidates.append((t,mkv[0],files))
    if len(candidates)!=1:
        report("EF_LIVE",{"status":"NO_UNIQUE_ALREADY_WORKING_MKV","candidate_count":len(candidates)})
    else:
        t,f,files=candidates[0];h=t["hash"];idx=f["id"];size=f["length"];url=base+"/play/"+h+"/"+str(idx)
        cs=snapshot(base,h);piece=cs["cache"].get("PiecesLength");offset=0 if len(files)==1 else None
        report("EF_LIVE_PRE",{"size":size,"snapshot":cs,"piece_length":piece,"file_offset_known":offset is not None,"method_budget_bytes":CAP,"method_budget_s":LIMIT,"cache_mode":"AS_FOUND_NO_RESET","playback_render_observation":"UNVERIFIED"})
        try:
            with req(url,headers={"Range":"bytes=0-63","Accept-Encoding":"identity"},timeout=4) as resp:
                rg=resp.headers.get("Content-Range");data=resp.read(64);ok=resp.status==206 and rg==f"bytes 0-63/{size}" and len(data)==64
            report("EF_RANGE",{"exact_206":ok,"bytes":len(data)})
            if ok:
                probe=safe_obj(base+"/ffp/"+h+"/"+str(idx))
                choices=[v for v in (probe or {}).get("streams",[]) if v.get("codec_type")=="subtitle" and v.get("codec_name")=="subrip" and str(v.get("tags",{}).get("language","")).lower() in ("eng","en","english") and type(v.get("index")) is int]
                report("EF_TRACK",{"english_subrip_count":len(choices)})
                if len(choices)==1: run_compare("TORRSERVER_LIVE",url,size,choices[0]["index"],base,h,piece,offset)
                else: report("EF_LIVE",{"status":"EN_SUBRIP_NOT_UNIQUE"})
            else: report("EF_LIVE",{"status":"RANGE_UNVERIFIED"})
        except Exception as e: report("EF_LIVE",{"status":"LIVE_PROBE_"+type(e).__name__})
# Reproducible local synthetic control, not a TorrServer claim.
try:
    srt=ROOT/"lab.srt";mkv=ROOT/"lab.mkv"
    def fmt(s): return f"{s//3600:02}:{s%3600//60:02}:{s%60:02},000"
    srt.write_text("".join(f"{i}\n{fmt(i-1)} --> {fmt(i)}\nSynthetic cue {i:03}\n\n" for i in range(1,141)),encoding="utf-8")
    result=subprocess.run([FF,"-nostdin","-hide_banner","-loglevel","error","-f","lavfi","-i","color=c=black:s=320x180:r=2:d=140","-i",str(srt),"-map","0:v","-map","1:s","-c:v","mpeg4","-c:s","srt","-metadata:s:s:0","language=eng","-y",str(mkv)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=30)
    if result.returncode==0 and mkv.is_file():
        report("EF_FIXTURE",{"size":mkv.stat().st_size,"expected_cues":140})
        run_compare("SYNTHETIC_LOCAL",None,mkv.stat().st_size,1,local=mkv)
    else: report("EF_FIXTURE",{"status":"GENERATION_FAILED"})
except Exception as e: report("EF_FIXTURE",{"status":type(e).__name__})
report("EF_LAB_END",{"production_changes":False,"provider_calls":0,"tv_commands":0,"note":"No cache reset; sequential trials are warm-cache biased; torrent counter deltas include concurrent readers. No direct playback render evidence."})
'@
$file=Join-Path $lab 'ef_lab.py'
[IO.File]::WriteAllText($file,$script,[Text.UTF8Encoding]::new($false))
& $py.Source $file $ff.Source $portsArg $lab
if ($LASTEXITCODE -ne 0) { throw 'EF_LAB_PYTHON_FAILED' }
} finally { Remove-Item -LiteralPath $lab -Recurse -Force -ErrorAction SilentlyContinue }
