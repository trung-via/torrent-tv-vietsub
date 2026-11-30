# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b22d277c'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne '2b6ecef1b1930b2235a60c848082fa07bc417f70' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1'){throw 'E1_READ_BINDING'}
 $f=$x.model_final
 $b=if($x.browser_marker_observed -eq $true){1}else{0}
 $v=if($null -ne $f){1}else{0}
 $s=0;$m=0;$t=0;$y=0;$r=0
 if($v){
  if($f['status'] -ceq 'REQUEST_CHECK_OK'){$s=1}
  if($f['marker'] -is [string] -and $f['marker'] -cmatch ('^TTV_E1_'+$original+'_[a-f0-9]{16}$')){$m=1}
  if($f['title'] -ceq $q.title){$t=1}
  if($f.Contains('year') -and $null -eq $f['year'] -and $null -eq $q.year){$y=1}
  if($f['request_id'] -ceq $original){$r=1}
 }
 $last=$null
 foreach($line in Get-Content -LiteralPath (Join-Path $run 'agy-stdout.jsonl')){
  try{$e=$line|ConvertFrom-Json -AsHashtable -ErrorAction Stop}catch{continue}
  if($e -is [System.Collections.IDictionary] -and $e['event'] -ceq 'result' -and $e['result'] -is [System.Collections.IDictionary] -and $e['result']['response'] -is [string]){$last=$e['result']['response']}
 }
 $j=0;$id=0;$shape='NONE'
 if($null -ne $last){
  $shape='TEXT'
  $str=$last.Trim()
  $fence=[string][char]96+[string][char]96+[string][char]96
  if($str.StartsWith($fence) -and $str.EndsWith($fence)){$shape='FENCED';$str=$str.Substring(3,$str.Length-6).Trim();if($str.StartsWith('json')){$str=$str.Substring(4).Trim()}}
  try{$obj=$str|ConvertFrom-Json -AsHashtable -ErrorAction Stop;if($obj -is [System.Collections.IDictionary]){$j=1;if($obj['request_id'] -ceq $original){$id=1}}}catch{}
 }
 $calls=0;$outputs=0;$errors=0;$list=0;$browser=0;$failure='UNCLASSIFIED'
 foreach($line in Get-Content -LiteralPath (Join-Path $run 'agy-stdout.jsonl')){
  try{$e=$line|ConvertFrom-Json -AsHashtable -ErrorAction Stop}catch{continue}
  if($e -isnot [System.Collections.IDictionary]){continue}
  $st=$e['step_update']
  if($st -isnot [System.Collections.IDictionary]){continue}
  if($st['tool_name'] -cne 'call_mcp_tool'){continue}
  $info=$st['tool_info']
  if($info -isnot [System.Collections.IDictionary]){continue}
  $params=$info['parameters']
  if($params -is [System.Collections.IDictionary]){
   $calls++
   if($params['ToolName'] -ceq 'list_pages'){$list++}
   if(@($params.Values) -contains 'ttv-browser'){$browser++}
  }
  if($info.Contains('output')){$outputs++}
  if($info['error'] -or $st['error']){$errors++}
 }
 $err=Get-Content -LiteralPath (Join-Path $run 'agy-stderr.txt') -Raw
 $combined=([string]$last)+' '+([string]$err)
 if($combined -match '(?i)quota|rate.limit|resource.exhausted|429'){$failure='QUOTA'}
 elseif($combined -match '(?i)cannot assist|can.t assist|copyright|piracy|policy|not able to comply|cannot comply|refus'){$failure='REFUSAL'}
 elseif($combined -match '(?i)not available|not connected|not found|unable to connect|connection refused|MCP.*error'){$failure='TOOL_OR_CONNECTION'}
 elseif($combined -match '(?i)authentication|unauthorized|sign.in|login required'){$failure='AUTH'}
 elseif($combined -match '(?i)timeout|timed out'){$failure='TIMEOUT'}
 $code='E1_TRACE_C'+$calls+'_O'+$outputs+'_E'+$errors+'_L'+$list+'_B'+$browser+'_'+$failure
}catch{$code='E1_READ_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
