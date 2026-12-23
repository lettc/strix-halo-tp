#Requires -Version 7.2
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High',DefaultParameterSetName='Report')]
param(
    [ValidateSet('Coordinator','Peer')][string]$Role='Coordinator',
    [string]$StorePath,
    [Parameter(ParameterSetName='Report')]
    [Parameter(Mandatory,ParameterSetName='Prune')]
    [ValidateRange(1,36500)][int]$OlderThanDays,
    [Parameter(Mandatory,ParameterSetName='Prune')][switch]$Prune,
    [Parameter(Mandatory,ParameterSetName='Init')][switch]$Initialize
)
$ErrorActionPreference='Stop'
$local=[Environment]::GetFolderPath('LocalApplicationData')
$defaultPeer=Join-Path $local 'llama.cpp'
if($PSBoundParameters.ContainsKey('StorePath') -and [string]::IsNullOrWhiteSpace($StorePath)){throw 'Empty StorePath'}
$custom=[bool]$StorePath
if(!$custom){
    $StorePath=if($Role -eq 'Coordinator'){Join-Path $local 'StrixTPv2'}elseif($env:LLAMA_CACHE){$env:LLAMA_CACHE}else{$defaultPeer}
}
$root=[IO.Path]::TrimEndingDirectorySeparator($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StorePath))
function Assert-PlainPath([string]$Path){
    for($d=[IO.DirectoryInfo]::new($Path);$null -ne $d;$d=$d.Parent){
        if($d.Exists -and ($d.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Use local directories without junctions or symlinks'}
    }
}
if($Initialize -and ($Role -ne 'Peer' -or !$custom)){throw 'Initialization requires a dedicated peer StorePath'}
$dir=$root
$owned=$Role -eq 'Coordinator'
Assert-PlainPath $root
if($Role -eq 'Peer'){
    $dir=Join-Path $root 'rpc'
    Assert-PlainPath $dir
    $marker=Join-Path $root '.strix-tp-peer-v1'
    $signature='Strix TP dedicated peer cache 1'
    if($Initialize){
        if($WhatIfPreference){throw 'Cannot initialize during preview'}
        if($root -eq $defaultPeer -or $root -eq [IO.Path]::GetPathRoot($root)){throw 'Use a new dedicated cache directory'}
        [void][IO.Directory]::CreateDirectory($root)
        if(![IO.File]::Exists($marker)){
            if(@(Get-ChildItem -LiteralPath $root -Force).Count){throw 'Use an empty directory for a new peer store'}
            $f=[IO.File]::Open($marker,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try{$b=[Text.Encoding]::ASCII.GetBytes($signature);$f.Write($b,0,$b.Length)}finally{$f.Dispose()}
        }
    }
    if($custom -and $root -ne $defaultPeer -and [IO.File]::Exists($marker)){
        $m=Get-Item -LiteralPath $marker -Force
        $owned=!($m.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $m.Length -eq $signature.Length -and [IO.File]::ReadAllText($marker) -ceq $signature
    }
    if(($Initialize -or $Prune) -and !$owned){throw 'Shared RPC caches are read-only. Specify a dedicated initialized peer StorePath'}
    if($Initialize){return $root}
}
function Assert-Stopped {
    if(Get-Process -Name llama-server,ggml-rpc-server -ErrorAction SilentlyContinue){throw 'Stop the servers before pruning'}
}
if($Prune){Assert-Stopped}
$cutoff=if($OlderThanDays){[datetime]::UtcNow.AddDays(-$OlderThanDays)}else{[datetime]::MinValue}
function Test-PlainFile($File){
    $File.Exists -and !($File.Attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))
}
function Test-Manifest($Entry,$Part){
    if(!(Test-PlainFile $Part) -or $Entry.Length -ne 240){return $false}
    $b=[IO.File]::ReadAllBytes($Entry.FullName)
    if($b.Length -ne 240){return $false}
    $sum=[Security.Cryptography.SHA256]::HashData([byte[]]$b[0..207])
    if([Convert]::ToHexString($sum) -cne [Convert]::ToHexString([byte[]]$b[208..239])){return $false}
    $n=@(0..25 | ForEach-Object {[BitConverter]::ToUInt64($b,$_ * 8)})
    $key="v1-$($n[1])-$($n[2])-$($n[8]).idx-tp2-$($n[21])-$($n[22])"
    return $n[0] -eq 1 -and $n[10] -eq 1 -and $n[20] -eq 2 -and $key -ceq $Entry.BaseName -and $n[16] -eq $Part.Length -and $n[19] -eq $Part.Length
}
function Get-Units {
    if(![IO.Directory]::Exists($dir)){return}
    foreach($item in Get-ChildItem -LiteralPath $dir -File -Force){
        if(!(Test-PlainFile $item)){continue}
        $files=@($item)
        if($Role -eq 'Peer'){
            if($item.Name -cnotmatch '^[0-9a-f]{16}$'){continue}
        }else{
            if($item.Name -cnotmatch '^v1-\d+-\d+-\d+\.idx-tp2-\d+-\d+\.entry$'){continue}
            $part=[IO.FileInfo]::new([IO.Path]::ChangeExtension($item.FullName,'part'))
            if(!(Test-Manifest $item $part)){continue}
            $files+=$part
        }
        $bytes=[long]0
        $latest=[datetime]::MinValue
        foreach($f in $files){
            $bytes+=$f.Length
            if($f.LastWriteTimeUtc -gt $latest){$latest=$f.LastWriteTimeUtc}
        }
        [pscustomobject]@{Files=$files;Bytes=$bytes;Written=$latest;Old=($latest -lt $cutoff)}
    }
}
$units=@(Get-Units)
$old=@($units | Where-Object Old)
$total=[long](($units|Measure-Object Bytes -Sum).Sum)
$eligible=[long](($old|Measure-Object Bytes -Sum).Sum)
$removed=0
if($Prune -and $old.Count -and $PSCmdlet.ShouldProcess($dir,"Remove $($old.Count) cache entries ($eligible bytes) last written more than $OlderThanDays days ago")){
    Assert-Stopped
    Assert-PlainPath $dir
    foreach($u in $old){
        foreach($file in $u.Files){
            $file.Refresh()
            if(!(Test-PlainFile $file) -or $file.LastWriteTimeUtc -gt $u.Written){throw 'Cache changed. Run the preview again'}
        }
        if($Role -eq 'Coordinator' -and !(Test-Manifest $u.Files[0] $u.Files[1])){throw 'Manifest changed'}
        foreach($file in $u.Files){Remove-Item -LiteralPath $file.FullName -ErrorAction Stop}
        $removed++
    }
}
[pscustomobject]@{Role=$Role;Directory=$dir;CanPrune=$owned;EntriesBefore=$units.Count;BytesBefore=$total;GBBefore=[math]::Round($total/1e9,3);OlderEntries=$old.Count;OlderBytes=$eligible;RemovedEntries=$removed}
