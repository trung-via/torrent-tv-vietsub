# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b25c7e22'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne 'd661cdab4ed721ef879ffa8659c5052cc6b50c9e' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $list=0;$hostSeen=0;$snap=0;$snapOut=0;$explicit=0;$strOut=0;$meta=0;$errors=0;$final=0;$status='NONE'
 $pending='';$browser=$false;$pidArg=$false
 foreach($line in Get-Content -LiteralPath (Join-Path $run 'agy-stdout.jsonl')){
  try{$e=$line|ConvertFrom-Json -AsHashtable -ErrorAction Stop}catch{continue}
  if($e -isnot [System.Collections.IDictionary]){continue}
  $st=$e['step_update']
  if($st -isnot [System.Collections.IDictionary] -or $st['tool_name'] -cne 'call_mcp_tool'){continue}
  $info=$st['tool_info']
  if($info -isnot [System.Collections.IDictionary]){continue}
  $params=$info['parameters']
  if($params -is [System.Collections.IDictionary] -and $params['ToolName']){
   $pending=[string]$params['ToolName'];$browser=@($params.Values) -contains 'ttv-browser';$pidArg=$false
   if($browser -and $pending -ceq 'list_pages'){$list++}
   if($browser -and $pending -ceq 'take_snapshot'){
    $snap++
    $argsList=@($params)
    foreach($key in @('Arguments','arguments','ToolArguments','toolArguments','Args','args','Parameters','parameters')){
     $v=$params[$key]
     if($v -is [string]){try{$v=$v|ConvertFrom-Json -AsHashtable -ErrorAction Stop}catch{continue}}
     if($v -is [System.Collections.IDictionary]){$argsList+=,$v}
    }
    foreach($v in $argsList){if($v['pageId'] -is [long] -or $v['pageId'] -is [int]){$pidArg=$true}}
   }
  }
  if($info['error'] -or $st['error']){$errors++}
  if(-not $info.Contains('output')){continue}
  $out=$info['output'];$raw=if($out -is [string]){$out}else{ConvertTo-Json -InputObject $out -Depth 12 -Compress}
  if($browser -and $pending -ceq 'list_pages' -and $raw -match 'https://(?:www\.)?ext\.to(?:/|$)'){$hostSeen++}
  if($browser -and $pending -ceq 'take_snapshot'){
   $snapOut++
   if($pidArg){$explicit++}
   if($out -is [string]){$strOut++}
   if($raw -match '(?i)\bModel[ ._-]+Citizen\b' -and $raw -match '\b2026\b'){$meta++}
  }
  $pending='';$browser=$false;$pidArg=$false
 }
 $f=$x['model_final']
 if($f -is [System.Collections.IDictionary] -and $f['request_id'] -ceq $original -and $f['title'] -ceq $q['title'] -and $f['year'] -eq $q['year']){
  $final=1
  if($f['status'] -cin @('MATCH_FOUND','NO_MATCH','UNKNOWN','ACCESS_BLOCKED')){$status=$f['status']}
 }
 $code='E1_SITE_L'+$list+'_H'+$hostSeen+'_S'+$snap+'_O'+$snapOut+'_P'+$explicit+'_T'+$strOut+'_M'+$meta+'_E'+$errors+'_F'+$final+'_'+$status
}catch{$code='E1_READ_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
