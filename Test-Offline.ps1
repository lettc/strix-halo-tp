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
        if($x.model -ne 'tp-test' -or $x.messages.Count -ne 1 -or $x.temperature -ne 0){throw 'request format'}
        $ans=switch -Regex ($x.messages[0].content){
            '^仅' {'95'}
            '^笔记本' {'20550 450'}
            '^列出' {'屏幕 内存 硬盘 电池 接口'}
            '^为公司' {'指南'}
            '^只输出可' {if($x.max_tokens -ne 768){throw 'coding limit'};'def select_quotes(rows, qty, budget): return []'}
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
    $state.wrapped=$true
    $w=@(& .\Benchmark.ps1 -ModelAlias tp-test -Coding)
    if($w[2].plain_format){throw 'explanation accepted as SQL'}
    $state.bad=$true
    try{$null=& .\Benchmark.ps1 -ModelAlias tp-test;throw 'failed negative test'}catch{if($_.Exception.Message -notlike '*checks failed*'){throw}}
    "syntax OK; smoke 3; soak 6; coding 3; invalid outputs rejected"
    $csv=Import-Csv .\results.csv
    if($csv.Count -lt 14){throw 'csv'}
    if(@(Import-Csv .\layer-runs.csv).Count -ne 24){throw 'layer sweep CSV'}
    if(@(Import-Csv .\coding\results.csv).Count -ne 4){throw 'coding CSV'}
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
        $hostFirst=(& .\Start-USB4.ps1 @argsForTest -Placement HostFirst) -join ' '
        $tensor=(& .\Start-USB4.ps1 @argsForTest -Mode Tensor) -join ' '
        if(!$peer.Contains('-dev RPC0,ROCm0 -sm layer -ts 20,21') -or !$peer.Contains('-devd ROCm0 -ngld 99 --spec-draft-n-max 3')){throw 'peer first'}
        if(!$hostFirst.Contains('-dev ROCm0,RPC0 -sm layer -ts 55,45')){throw 'host first'}
        if(!$tensor.Contains('-dev ROCm0,RPC0 -sm tensor -ts 1,1') -or !$tensor.Contains('-lm none -lzm on')){throw 'tensor'}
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
} finally {
    Pop-Location
}
