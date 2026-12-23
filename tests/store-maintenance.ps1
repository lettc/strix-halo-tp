#Requires -Version 7.2
$ErrorActionPreference='Stop'
$tool=Join-Path $PSScriptRoot '..\Manage-TPStore.ps1'
$root=Join-Path ([IO.Path]::GetTempPath()) ('tp-test-'+[guid]::NewGuid().ToString('N'))
$peer=Join-Path $root 'peer'
$old=[datetime]::UtcNow.AddDays(-60)
$made=[Collections.Generic.List[string]]::new()
function Write-Fixture([string]$Name,[byte[]]$Bytes){
    $path=Join-Path $root $Name
    [IO.File]::WriteAllBytes($path,$Bytes)
    $made.Add($path)
    [IO.File]::SetLastWriteTimeUtc($path,$old)
}
try {
    $before=& $tool -StorePath $root
    if($before.EntriesBefore -ne 0 -or (Test-Path -LiteralPath $root)){throw 'Report created a store'}
    $init=& $tool -StorePath $peer -Role Peer -Initialize
    if($init -ne $peer){throw 'Peer root'}
    $made.Add((Join-Path $peer '.strix-tp-peer-v1'))
    [void][IO.Directory]::CreateDirectory((Join-Path $peer 'rpc'))
    Write-Fixture 'peer\rpc\0123456789abcdef' (1,2,3)
    Write-Fixture 'peer\rpc\unrelated.txt' (4,5)
    Write-Fixture 'unrelated.part' (6)
    try{& $tool -Role Peer -StorePath $root -Initialize;throw 'Adopted non-empty store'}catch{if($_.Exception.Message -notlike 'Use an empty*'){throw}}
    try{& $tool -Role Peer -StorePath $root -Prune -OlderThanDays 30 -WhatIf;throw 'Pruned shared store'}catch{if($_.Exception.Message -notlike 'Shared RPC*'){throw}}
    $key='v1-11-22-33.idx-tp2-44-55'
    $buf=[byte[]]::new(240)
    $fields=@{0=1;1=11;2=22;8=33;10=1;16=4;19=4;20=2;21=44;22=55}
    foreach($i in $fields.Keys){[BitConverter]::GetBytes([uint64]$fields[$i]).CopyTo($buf,$i*8)}
    [Security.Cryptography.SHA256]::HashData([byte[]]$buf[0..207]).CopyTo($buf,208)
    Write-Fixture "$key.entry" $buf
    Write-Fixture "$key.part" (1,2,3,4)
    Write-Fixture 'v1-11-22-66.idx-tp2-44-55.entry' ([byte[]]::new(240))
    Write-Fixture 'v1-11-22-66.idx-tp2-44-55.part' (1,2,3,4)
    $a=& $tool -StorePath $root -OlderThanDays 30
    $b=& $tool -Role Peer -StorePath $peer -OlderThanDays 30
    if($a.OlderEntries -ne 1 -or $a.BytesBefore -ne 244 -or $b.BytesBefore -ne 3 -or !$b.CanPrune){throw 'Fixture sizes'}
    if(Get-Process -Name llama-server,ggml-rpc-server -ErrorAction SilentlyContinue){
        try{& $tool -StorePath $root -Prune -OlderThanDays 30 -WhatIf;throw 'Pruning while running'}catch{if($_.Exception.Message -notlike 'Stop the servers*'){throw}}
    }else{
        $r=& $tool -StorePath $root -Prune -OlderThanDays 30 -WhatIf
        if($r.RemovedEntries -or !(Test-Path -LiteralPath "$root\$key.part")){throw 'Preview changed store'}
        $r=& $tool -StorePath $root -Prune -OlderThanDays 90 -Confirm:$false
        if($r.RemovedEntries){throw 'Age filter'}
        $r=& $tool -StorePath $root -Prune -OlderThanDays 30 -Confirm:$false
        $p=& $tool -StorePath $peer -Role Peer -Prune -OlderThanDays 30 -Confirm:$false
        if($r.RemovedEntries -ne 1 -or $p.RemovedEntries -ne 1 -or (Test-Path -LiteralPath "$root\$key.part") -or
           !(Test-Path -LiteralPath "$root\unrelated.part") -or !(Test-Path -LiteralPath "$peer\rpc\unrelated.txt") -or
           !(Test-Path -LiteralPath "$root\v1-11-22-66.idx-tp2-44-55.part")){throw 'Selective pruning'}
    }
    'TP cache report and maintenance checks passed'
}finally{
    foreach($f in $made){if([IO.File]::Exists($f)){[IO.File]::Delete($f)}}
    foreach($d in "$peer\rpc",$peer,$root){if([IO.Directory]::Exists($d)){[IO.Directory]::Delete($d,$false)}}
}
