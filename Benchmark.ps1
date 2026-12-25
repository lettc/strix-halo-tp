#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ModelAlias,
    [ValidateRange(1,65535)][int]$Port=18085,
    [switch]$Soak,
    [switch]$Coding,
    [ValidateRange(1,10)][int]$CodingPairs=1,
    [switch]$PrintAnswers
)
$ErrorActionPreference = 'Stop'
if($PSBoundParameters.ContainsKey('CodingPairs') -and (!$Coding -or $Soak)){
    throw 'CodingPairs requires -Coding without -Soak'
}
$cases = @(
    @{key='math'; prompt='仅输出数字。37加58等于多少？'}
    @{key='quote'; prompt='笔记本6800元每台，买3台，配送费合计150元，预算21000元。只用中文列式回答总价与余额。'}
    @{key='checklist'; prompt='列出5项笔记本电脑到货验收操作，涵盖屏幕、内存、硬盘、电池、接口。每项一句。'}
)
if($Soak){
    $cases += @{key='guide'; prompt='为公司采购人员写一份约650字的笔记本电脑选型指南，分6节，讲清预算、性能、屏幕、接口、续航与售后。'}
    $cases += $cases[1],$cases[0]
}
$limit = if($Soak){1050}else{256}
if($Coding){
    $pair=@(Get-Content "$PSScriptRoot/coding/prompts.json" -Raw -Encoding utf8|ConvertFrom-Json)
    $codingCases=@($cases[0])+($pair*$CodingPairs)
    if($CodingPairs -gt 1){$limit=1050}
    if($Soak){
        $cases=$codingCases+$cases
        $edit=(Get-Content "$PSScriptRoot/coding/rename.txt" -Raw -Encoding utf8).Replace("`r",'').TrimEnd()
        $expected=($edit -split "`n`n",2)[1].Replace('best','winners')
        $cases+=@{key='rename';prompt=$edit}
    }else{$cases=$codingCases}
}
$errorsFound = 0
$index = 0
foreach($item in $cases){
    $index++
    $maxTokens=if($Coding -and $index -le 3){768}else{$limit}
    $req=@{
        model=$ModelAlias
        messages=@(@{role='user';content=$item.prompt})
        temperature=0
        max_tokens=$maxTokens
        stream=$false
    } | ConvertTo-Json -Depth 6
    $res=Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$Port/v1/chat/completions" -NoProxy -MaximumRedirection 0 -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($req)) -TimeoutSec 600
    $choice=$res.choices[0]
    $answer=([string]$choice.message.content).Trim()
    $t=$res.timings
    if(!$t -or $null -eq $t.predicted_per_second){throw 'Missing llama.cpp timings'}
    if($PrintAnswers){Write-Host $answer}
    $digits=$answer -replace '[,，]',''
    $ok = $answer.Length -gt 0 -and $choice.finish_reason -eq 'stop'
    switch($item.key){
        'rename' {$ok=$ok -and $answer.Replace("`r",'').Equals($expected,[StringComparison]::Ordinal)}
        'math' {$ok=$ok -and $answer -eq '95'}
        'quote' {$ok=$ok -and $digits -match '(?<!\d)20550(?!\d)' -and $digits -match '(?<!\d)450(?!\d)'}
        'checklist' {foreach($word in '屏幕','内存','硬盘','电池','接口'){$ok=$ok -and $answer.Contains($word)}}
    }
    if(!$ok){$errorsFound++}
    $result=[ordered]@{
        workload=$item.key
        basic_check=$ok
        finish=$choice.finish_reason
        generated=$t.predicted_n
        decode_tok_s=$t.predicted_per_second
        prompt_ms=$t.prompt_ms
        decode_ms=$t.predicted_ms
        request_seconds=[math]::Round(($t.prompt_ms+$t.predicted_ms)/1000,3)
    }
    if($Coding){
        if($CodingPairs -gt 1){
            $result['pair']=[int][math]::Floor($index/2)
            $result['draft_proposed']=$t.draft_n
            $result['draft_accepted']=$t.draft_n_accepted
            $result['answer_sha256']=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                [Text.Encoding]::UTF8.GetBytes($answer.Replace("`r`n","`n")))).ToLowerInvariant()
        }
        # Surface wrappers or explanations without executing generated text.
        $result['plain_format']=switch($item.key){
            'rename' {$ok}
            'python' {$answer -cmatch '^def\s+select_quotes\s*\(' -and $answer -notmatch '\x60{3}'}
            'sql' {$answer -match '^(?:SELECT|WITH)\b[^;]*;?\s*$' -and $answer -notmatch '\x60{3}'}
            default {$null}
        }
    }
    [pscustomobject]$result
}
if($errorsFound){throw "$errorsFound basic checks failed. Inspect the answers before using timings."}
