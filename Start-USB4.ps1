#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Peer','Coordinator')][string]$Role,
    [Parameter(Mandatory)][string]$Bin,
    [Parameter(Mandatory)][ipaddress]$Other,
    [string]$Model,
    [string]$Draft,
    [ValidateRange(1024,65535)][int]$RpcPort=50195,
    [switch]$Check
)
$ErrorActionPreference='Stop'
$nic=@(Get-NetAdapter | Where-Object {$_.InterfaceDescription -like '*USB4*P2P*' -and $_.Status -eq 'Up'})
if($nic.Count -ne 1){throw 'Expected exactly one active USB4 P2P adapter'}
$v4=@(Get-NetIPAddress -InterfaceIndex $nic[0].ifIndex -AddressFamily IPv4 -AddressState Preferred)
if($v4.Count -ne 1){throw 'Expected a single preferred USB4 IPv4 address'}
$local=$v4[0].IPAddress
$remote=$Other.ToString()
if($local -notlike '169.254.*' -or $remote -notlike '169.254.*' -or $local -eq $remote){
    throw 'Use distinct IPv4 link-local addresses on a dedicated cable'
}
$route=[Net.Sockets.UdpClient]::new()
try {
    $route.Connect($Other,$RpcPort)
    if($route.Client.LocalEndPoint.Address.ToString() -ne $local){throw 'Route does not select USB4'}
} finally {$route.Dispose()}
$root=(Resolve-Path -LiteralPath $Bin).Path
if($Role -eq 'Peer'){
    $exe=(Get-Item -LiteralPath (Join-Path $root 'ggml-rpc-server.exe')).FullName
    if($Check){'Peer files and route OK';return}
    $rule='StrixHaloTP-'+[guid]::NewGuid().ToString('N')
    try {
        New-NetFirewallRule -Name $rule -DisplayName $rule -LocalAddress $local -RemoteAddress $remote -InterfaceAlias $nic[0].InterfaceAlias -Direction Inbound -Action Allow -Protocol TCP -LocalPort $RpcPort -Program $exe | Out-Null
        Write-Host "Temporary firewall rule $rule"
        & $exe -H $local -p $RpcPort -d ROCm0 -c
        if($LASTEXITCODE){throw "RPC exited with $LASTEXITCODE"}
    } finally {
        Remove-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue
        if(Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue){Write-Warning "Remove leftover rule $rule"}
    }
} else {
    $exe=(Get-Item -LiteralPath (Join-Path $root 'llama-server.exe')).FullName
    if(!$Model){throw 'Specify the first GGUF shard with -Model'}
    $first=(Get-Item -LiteralPath $Model).FullName
    $options=@('-m',$first,'--host','127.0.0.1','--port','18085','--rpc',"$($remote):$RpcPort",
               '-dev','ROCm0,RPC0','-ngl','99','-sm','tensor','-ts','1,1','-ctk','f16','-ctv','f16',
               '-fit','off','-lm','none','-lzm','on','-c','262144','-np','1','-fa','on','-b','256',
               '-ub','128','--jinja','--reasoning','off','-lv','4','--alias','tp-test')
    if($Draft){
        $options+=@('--spec-type','draft-dspark','-md',(Get-Item -LiteralPath $Draft).FullName,
                    '-devd','ROCm0','-ngld','99','--spec-draft-n-max','3')
    }
    if($Check){'Coordinator files and route OK';return}
    & $exe @options
    if($LASTEXITCODE){throw "Server exited with $LASTEXITCODE"}
}
