#Requires -Version 7.2
# No model, network, driver, or firewall access. Exercise only mock requests and argument previews.
$ErrorActionPreference='Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
    foreach($file in (Get-ChildItem *.ps1)){
        $tokens=$null;$syntax=$null
        $null=[System.Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$syntax)
        if($syntax){throw $syntax}
    }
    $state=@{bad=$false;wrapped=$false}
    function Invoke-RestMethod {
        param($Uri,$Method,[switch]$NoProxy,$MaximumRedirection,$ContentType,$Body,$TimeoutSec)
        $x=[Text.Encoding]::UTF8.GetString($Body)|ConvertFrom-Json
        if($state.ContainsKey('limits')){$state.limits.Add($x.max_tokens)}
        if($x.model -ne 'tp-test' -or $x.messages.Count -ne 1 -or $x.temperature -ne 0){throw 'request format'}
        $ans=switch -Regex ($x.messages[0].content){
            '^仅' {'95'}
            '^笔记本' {'20550 450'}
            '^列出' {'屏幕 内存 硬盘 电池 接口'}
            '^为公司' {'指南'}
            '^下面是给采购部门' {
                $source=($x.messages[0].content -split "`n`n",2)[1]
                if($state.unchanged){$source}else{$source.Replace('best','winners')}
            }
            '^只输出可' {if(!$state.repeated -and $x.max_tokens -ne 768){throw 'coding limit'};'def select_quotes(rows, qty, budget): return []'}
            '^只输出一条' {if($state.wrapped){'explanation SELECT 1;'}else{'SELECT 1;'}}
            default {throw 'unexpected prompt'}
        }
        if($state.bad){$ans=''}
        @{choices=@(@{message=@{content=$ans};finish_reason='stop'});timings=@{predicted_per_second=20;predicted_n=5;prompt_ms=2;predicted_ms=5}}
    }
    $a=@(& .\Benchmark.ps1 -ModelAlias tp-test)
    $b=@(& .\Benchmark.ps1 -ModelAlias tp-test -Soak)
    if($a.Count -ne 3 -or $b.Count -ne 6){throw 'benchmark count'}
    $c=@(& .\Benchmark.ps1 -ModelAlias tp-test -Coding)
    if($c.Count -ne 3 -or !$c[1].plain_format -or !$c[2].plain_format){throw 'code format'}
    $state.limits=[Collections.Generic.List[int]]::new()
    $combined=@(& .\Benchmark.ps1 -ModelAlias tp-test -Coding -Soak)
    if(($combined.workload -join ',') -ne 'math,python,sql,math,quote,checklist,guide,quote,math,rename'){throw 'combined sequence'}
    if(($state.limits -join ',') -ne '768,768,768,1050,1050,1050,1050,1050,1050,1050'){throw 'combined limits'}
    $state.Remove('limits')
    $state.repeated=$true
    $state.limits=[Collections.Generic.List[int]]::new()
    $repeated=@(& .\Benchmark.ps1 -ModelAlias tp-test -Coding -CodingPairs 3)
    if(($repeated.workload -join ',') -ne 'math,python,sql,python,sql,python,sql' -or
       ($repeated.pair -join ',') -ne '0,1,1,2,2,3,3' -or
       ($state.limits -join ',') -ne '768,768,768,1050,1050,1050,1050' -or
       $repeated[0].answer_sha256 -ne 'ad48ff99415b2f007dc35b7eb553fd1eb35ebfa2f2f308acd9488eeb86f71fa8' -or
       $repeated[1].answer_sha256 -ne $repeated[5].answer_sha256){throw 'coding pairs'}
    $state.Remove('limits')
    $state.Remove('repeated')
    try{$null=& .\Benchmark.ps1 -ModelAlias tp-test -Coding -Soak -CodingPairs 3;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'CodingPairs requires*'){throw}}
    $state.unchanged=$true
    try{$null=& .\Benchmark.ps1 -ModelAlias tp-test -Coding -Soak;throw 'rename error accepted'}catch{if($_.Exception.Message -notlike '1 basic checks failed*'){throw}}
    $state.Remove('unchanged')
    $lookup=Import-Csv .\coding\lookup.csv
    if($lookup.Count -ne 20){throw 'lookup measurement count'}
    foreach($row in $lookup){
        if($row.finish -ne 'stop' -or $row.identical_text -ne 'yes'){throw 'lookup result'}
        if([math]::Abs(([double]$row.prompt_ms+[double]$row.decode_ms)/1000-[double]$row.request_seconds) -gt 0.00051){throw 'lookup timing'}
    }
    $state.wrapped=$true
    $w=@(& .\Benchmark.ps1 -ModelAlias tp-test -Coding)
    if($w[2].plain_format){throw 'explanation accepted as SQL'}
    $state.bad=$true
    try{$null=& .\Benchmark.ps1 -ModelAlias tp-test;throw 'failed negative test'}catch{if($_.Exception.Message -notlike '*checks failed*'){throw}}
    "syntax OK; smoke 3; soak 6; coding 3; combined 10; invalid outputs rejected"
    $csv=Import-Csv .\results.csv
    if($csv.Count -lt 14){throw 'csv'}
    if(@(Import-Csv .\layer-runs.csv).Count -ne 24){throw 'layer sweep CSV'}
    $trials=Import-Csv .\pipeline-runs.csv
    if($trials.Count -ne 36){throw 'pipeline CSV'}
    foreach($id in 1..4){
        $measurements=@($trials | Where-Object trial -eq $id)
        if(($measurements.workload -join ',') -ne 'math,python,sql,math,quote,checklist,guide,quote,math'){throw 'pipeline sequence'}
        if(($measurements.output_tokens -join ',') -ne '2,168,121,2,26,161,658,26,2'){throw 'pipeline lengths'}
        foreach($item in $measurements){
            if($item.finish -ne 'stop' -or [long]$item.load_tx_bytes -gt [long]$item.run_tx_bytes){throw 'incomplete pipeline trial'}
            $seconds=([double]$item.prompt_ms+[double]$item.decode_ms)/1000
            if([math]::Abs($seconds-[double]$item.request_seconds) -gt 0.00051){throw 'pipeline timing'}
        }
    }
    if(@(Import-Csv .\coding\results.csv).Count -ne 4){throw 'coding CSV'}
    $startup=Import-Csv .\startup-runs.csv
    if($startup.Count -ne 42){throw 'startup CSV'}
    foreach($item in $startup){
        $seconds=([double]$item.prompt_ms+[double]$item.decode_ms)/1000
        if($item.truncated -ne '0' -or [math]::Abs($seconds-[double]$item.request_seconds) -gt 0.00051){throw 'invalid request'}
        if($item.run_tx_bytes -and [long]$item.load_tx_bytes -gt [long]$item.run_tx_bytes){throw 'invalid TX'}
        if($item.draft_depth -eq '0' -and $item.draft_proposed){throw 'unexpected proposals'}
        if([int]$item.draft_accepted -gt [int]$item.draft_proposed){throw 'invalid draft counts'}
    }
    $tp=Import-Csv .\tp-coding.csv
    $pairRuns=@($tp | Group-Object trial)
    if($pairRuns.Count -ne 7){throw 'Missing paired TP measurements'}
    foreach($session in $pairRuns){
        $pair=$session.Group
        if(($pair.workload -join ',') -ne 'python,sql' -or ($pair.generated -join ',') -ne '168,121'){throw 'Unexpected code workloads'}
        foreach($row in $pair){
            $rate=1000*([int]$row.generated-1)/[double]$row.decode_ms
            if([math]::Abs($rate-[double]$row.decode_tok_s) -gt 0.0001 -or $row.match -ne 'yes'){throw 'Invalid paired TP data'}
        }
        if($pair[0].ready_s -ne $pair[1].ready_s -or [double]$pair[0].ready_s -le 0){throw 'Invalid TP startup data'}
    }
    $matched=@(Import-Csv .\tp-draft-comparison.csv)
    $hashes=@{}
    if($matched.Count -ne 30){throw 'Expected five sets of six requests'}
    foreach($label in 'layer-none-0','layer-dspark-3','layer-dspark-5','tensor-none-0','tensor-dspark-5'){
        $requests=@($matched|Where-Object {"$($_.split)-$($_.draft)-$($_.draft_depth)" -eq $label})
        if(($requests.task -join ',') -ne 'python,sql,python,sql,python,sql' -or
           ($requests.pair -join ',') -ne '1,1,2,2,3,3' -or
           ($requests.generated -join ',') -ne '168,121,168,121,168,121'){throw "Invalid trial $label"}
        foreach($row in $requests){
            if($row.answer_sha256 -cnotmatch '^[0-9a-f]{64}$' -or
               ($hashes.ContainsKey($row.task) -and $hashes[$row.task] -ne $row.answer_sha256)){
                throw "Output mismatch in $label"
            }
            $hashes[$row.task]=$row.answer_sha256
            $accepted=[int]$row.draft_accepted
            $proposed=[int]$row.draft_proposed
            if([double]$row.decode_ms -le 0 -or [double]$row.prompt_ms -le 0 -or
               $accepted -lt 0 -or $accepted -gt $proposed -or
               (($proposed -gt 0) -ne ($row.draft -eq 'dspark'))){throw "Invalid timings or draft counts in $label"}
        }
    }
    $cacheRuns=Import-Csv .\tp-cache.csv
    $reloads=@($cacheRuns | Where-Object trial -like 'release-reload-*')
    if($cacheRuns.Count -ne 8 -or $reloads.Count -ne 2){throw 'Missing TP cache measurements'}
    foreach($row in $cacheRuns){
        $rate=287000 / ([double]$row.python_decode_ms + [double]$row.sql_decode_ms)
        if($row.match -ne 'yes' -or $row.python_tokens -ne '168' -or $row.sql_tokens -ne '121' -or
           [math]::Abs($rate-[double]$row.combined_tok_s) -gt 0.00001 -or
           [double]$row.ready_s -le 0 -or [long]$row.outbound_bytes -le 0 -or
           [int]$row.hits -lt 0 -or [int]$row.hits -gt [int]$row.eligible){throw 'Invalid TP cache data'}
    }
    foreach($row in $reloads){
        if($row.hits -ne '360' -or $row.eligible -ne $row.hits){throw 'Incomplete TP cache reload'}
    }
    $switchRuns=Import-Csv .\tp-models.csv
    if(($switchRuns.run -join ',') -ne '1,2,3,4,5,6' -or @($switchRuns | Group-Object model).Count -ne 2){throw 'TP model sequence'}
    foreach($model in $switchRuns | Group-Object model){
        $off,$build,$use=$model.Group
        if(($model.Group.store -join ',') -ne 'off,prepare,reload' -or [int]$build.eligible -le 0 -or
           $build.new -ne $build.eligible -or $use.eligible -ne $build.eligible -or $use.hits -ne $use.eligible -or
           $use.new -ne '0' -or $build.hits -ne '0'){throw 'TP model cache accounting'}
        foreach($trial in $model.Group){
            if([double]$trial.ready_s -le 0 -or [long]$trial.outbound_bytes -le 0 -or $trial.answers_match -ne 'yes' -or
               $trial.arithmetic -ne '95' -or $trial.total -ne '20550' -or $trial.balance -ne '450'){throw 'TP model measurements'}
        }
    }
    $allocRuns=Import-Csv .\allocation.csv
    if($allocRuns.Count -ne 18){throw 'Expected two allocation trials'}
    foreach($label in 'serial','parallel'){
        $batch=@($allocRuns|Where-Object trial -eq $label)
        if(($batch.workload -join ',') -ne 'math,python,sql,math,quote,checklist,guide,quote,math'){throw "Unexpected request order in $label"}
        if(($batch.tokens -join ',') -ne '2,168,121,2,26,161,658,26,2'){throw "Unexpected output lengths in $label"}
        if(@($batch.ready_seconds|Select-Object -Unique).Count -ne 1){throw 'Inconsistent readiness'}
        foreach($item in $batch){
            if($item.finish -ne 'stop' -or $item.matches_control -ne 'True'){throw "Mismatch in $label"}
            if([long]$item.total_tx_bytes -lt [long]$item.load_tx_bytes -or [double]$item.ready_seconds -le 0){throw 'Invalid allocation counters'}
        }
    }
    foreach($m in (Get-ChildItem *.md)){
        foreach($link in [regex]::Matches((Get-Content $m -Raw -Encoding utf8),'\]\(([^)]+)\)')){
            $target=$link.Groups[1].Value.Split('#')[0]
            if($target -and $target -notlike 'https:*' -and !(Test-Path -LiteralPath $target)){throw $target}
        }
    }
    'CSV and file links OK'
    $tmp=New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
    try {
        $dummy=New-Item -ItemType File -Path "$tmp\llama-server.exe"
        $fake=New-Item -ItemType File -Path "$tmp\example.gguf"
        $x=@(& .\Start-USB4.ps1 -Role Single -Bin $tmp.FullName -Model $fake.FullName -Preview)
        if($x -contains '--rpc' -or $x -notcontains 'ROCm0' -or $x -notcontains '262144'){throw 'single'}
        $argsForTest=@{Role='Coordinator';Bin=$tmp.FullName;Model=$fake.FullName;Preview=$true}
        $peer=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -StageWeights) -join ' '
        $direct=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DraftDepth 5 -DirectIO) -join ' '
        if(!$direct.Contains('-lm dio -lzm on') -or !$direct.Contains('--spec-draft-n-max 5')){throw 'direct'}
        $pipe=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DirectIO -Pipeline) -join ' '
        $auto=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DirectIO -AutoDraft) -join ' '
        if(!$pipe.Contains('-devd ROCm0') -or !$pipe.Contains('-lm dio -lzm on')){throw 'pipeline'}
        $idx=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DirectIO -Pipeline -Index -Prefetch -DraftOnly) -join ' '
        if(!$idx.Contains('--spec-type draft-dspark') -or $idx.Contains('ngram') -or !$idx.Contains('-ts 20,21')){throw 'indexed placement'}
        $alloc=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DirectIO -Pipeline -Index -Prefetch -ParallelAlloc -DraftOnly) -join ' '
        if($idx -ne $alloc){throw 'allocation changed inference arguments'}
        try{& .\Start-USB4.ps1 @argsForTest -ParallelAlloc;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*requires -Prefetch*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -Index;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*requires -Pipeline*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -Prefetch;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*requires -Index*'){throw}}
        if(!$pipe.Contains('--spec-type ngram-map-k,draft-dspark --spec-ngram-map-k-size-n 5 --spec-ngram-map-k-size-m 3')){throw 'lookup arguments'}
        $layerControl=@{Mode='Layer';Placement='PeerFirst';DirectIO=$true;Pipeline=$true;Index=$true;Prefetch=$true;ParallelAlloc=$true}
        $layerOff=(& .\Start-USB4.ps1 @argsForTest @layerControl) -join ' '
        $layerOn=(& .\Start-USB4.ps1 @argsForTest @layerControl -Draft $fake.FullName -DraftDepth 5 -DraftOnly) -join ' '
        if(!$layerOff.Contains('-sm layer -ts 20,21') -or $layerOff.Contains(' -md ') -or
           !$layerOn.StartsWith($layerOff+' --spec-type draft-dspark ') -or !$layerOn.Contains('--spec-draft-n-max 5') -or
           $layerOn.Contains('ngram')){throw 'Layer DSpark comparison'}
        if($direct.Contains('ngram') -or $auto.Contains('ngram')){throw 'unexpected lookup'}
        if($auto.Contains('-devd') -or !$auto.Contains('--spec-type draft-dspark')){throw 'draft placement'}
        try{& .\Start-USB4.ps1 @argsForTest -Pipeline;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*requires -DirectIO*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -AutoDraft;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*AutoDraft requires*'){throw}}
        $gated=(& .\Start-USB4.ps1 @argsForTest -Draft $fake.FullName -DraftDepth 5 -DirectIO -GateDraft) -join ' '
        if(!$gated.Contains('--spec-draft-p-min 0.5') -or $direct.Contains('--spec-draft-p-min')){throw 'confidence threshold'}
        try{& .\Start-USB4.ps1 @argsForTest -GateDraft;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*DraftDepth 5*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -StreamCache;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*peer only*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -StageWeights -DirectIO;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*without StageWeights*'){throw}}
        $hostFirst=(& .\Start-USB4.ps1 @argsForTest -Placement HostFirst) -join ' '
        $tensor=(& .\Start-USB4.ps1 @argsForTest -Mode Tensor) -join ' '
        if(!$peer.Contains('-dev RPC0,ROCm0 -sm layer -ts 20,21') -or !$peer.Contains('-devd ROCm0 -ngld 99 --spec-draft-n-max 3')){throw 'peer first'}
        if(!$hostFirst.Contains('-dev ROCm0,RPC0 -sm layer -ts 55,45')){throw 'host first'}
        if(!$tensor.Contains('-dev ROCm0,RPC0 -sm tensor -ts 1,1') -or !$tensor.Contains('-lm none -lzm on')){throw 'tensor'}
        $fast=(& .\Start-USB4.ps1 @argsForTest -Mode Tensor -PairTP -Draft $fake.FullName) -join ' '
        $cachePath=Join-Path $tmp.FullName 'unused'
        $cached=(& .\Start-USB4.ps1 @argsForTest -Mode Tensor -PairTP -Draft $fake.FullName -TPStore -StorePath $cachePath) -join ' '
        $control=(& .\Start-USB4.ps1 @argsForTest -PairTP -TPStore -NoDraft -StorePath $cachePath) -join ' '
        if($control -ne (($cached -split ' --spec-type ')[0]+' --spec-type none')){throw 'PairTP changed the target setup'}
        foreach($conflict in @(@{Draft=$fake.FullName},@{DraftDepth=5})){
            try{& .\Start-USB4.ps1 @argsForTest -PairTP -Mode Tensor -NoDraft @conflict;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'NoDraft requires*'){throw}}
        }
        if($cached -ne $fast -or (Test-Path -LiteralPath $cachePath)){throw 'TP cache preview changed arguments or wrote files'}
        $generic=(& .\Start-USB4.ps1 @argsForTest -TPStore -StorePath $cachePath) -join ' '
        if(!$generic.Contains('-sm tensor -ts 1,1') -or !$generic.Contains('-lm dio -lzm on') -or
           $generic.Contains('--spec') -or $generic.Contains('-md ') -or (Test-Path -LiteralPath $cachePath)){throw 'Draft-free TP preview'}
        try{& .\Start-USB4.ps1 @argsForTest -Mode Layer -TPStore;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'TPStore requires*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -TPStore -Draft $fake.FullName;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'Use -PairTP*'){throw}}
        try{& .\Start-USB4.ps1 -Role Single -Bin $tmp.FullName -Model $fake.FullName -TPStore -Preview;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'TPStore requires*'){throw}}
        try{& .\Start-USB4.ps1 @argsForTest -StorePath $cachePath;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'StorePath requires*'){throw}}
        foreach($expected in '-sm tensor -ts 1,1','-lm dio -lzm on','-c 262144','--spec-type draft-dspark','-devd ROCm0','--spec-draft-n-max 5','--spec-draft-p-min 0'){
            if(!$fast.Contains($expected)){throw "PairTP missing $expected"}
        }
        foreach($bad in @(@{},@{Mode='Tensor'},@{Mode='Tensor';Draft=$fake.FullName;DraftDepth=3})){
            try{& .\Start-USB4.ps1 @argsForTest -PairTP @bad;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike 'PairTP requires*'){throw}}
        }
        try{& .\Start-USB4.ps1 @argsForTest -Mode Tensor -StageWeights;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*Layer coordinator*'){throw}}
        try{& .\Start-USB4.ps1 -Role Coordinator -Mode Layer -Bin $tmp.FullName -Model $fake.FullName -Check;throw 'invalid accepted'}catch{if($_.Exception.Message -notlike '*Specify the other*'){throw}}
    } finally {
        foreach($name in 'example.gguf','llama-server.exe'){
            $target=Join-Path $tmp.FullName $name
            if(Test-Path -LiteralPath $target){Remove-Item -LiteralPath $target}
        }
        Remove-Item -LiteralPath $tmp.FullName
    }
    'Single, both layer placements, TP and invalid options passed'
    & .\tests\store-maintenance.ps1
} finally {
    Pop-Location
}
