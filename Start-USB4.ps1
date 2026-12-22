#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Peer','Coordinator','Single')][string]$Role,
    [Parameter(Mandatory)][string]$Bin,
    [ipaddress]$Other,
    [ValidateSet('Layer','Tensor')][string]$Mode='Layer',
    [ValidateSet('PeerFirst','HostFirst')][string]$Placement='PeerFirst',
    [ValidateRange(1,5)][int]$DraftDepth=3,
    [switch]$GateDraft,
    [switch]$StageWeights,
    [switch]$StreamCache,
    [switch]$DirectIO,
    [switch]$Pipeline,
    [switch]$AutoDraft,
    [string]$Model,
    [string]$Draft,
    [ValidateRange(1024,65535)][int]$RpcPort=50195,
    [switch]$Check,
    [switch]$Preview
)
$ErrorActionPreference='Stop'
if($Pipeline -and !$DirectIO){throw 'Pipeline requires -DirectIO on the Layer coordinator'}
if($AutoDraft -and (!$Draft -or $Role -ne 'Coordinator' -or $Mode -ne 'Layer')){
    throw 'AutoDraft requires a Layer coordinator and -Draft'
}
if($GateDraft -and (!$Draft -or $DraftDepth -ne 5 -or $Role -ne 'Coordinator' -or $Mode -ne 'Layer')){
    throw 'GateDraft requires a Layer coordinator and a DSpark draft with -DraftDepth 5'
}
if($StreamCache -and $Role -ne 'Peer'){throw 'StreamCache is for the peer only'}
if($DirectIO -and ($StageWeights -or $Role -ne 'Coordinator' -or $Mode -ne 'Layer')){
    throw 'DirectIO requires the Layer coordinator without StageWeights'
}
if($PSBoundParameters.ContainsKey('Placement') -and ($Role -ne 'Coordinator' -or $Mode -ne 'Layer')){
    throw 'Placement is for the Layer coordinator only'
}
if($PSBoundParameters.ContainsKey('DraftDepth') -and !$Draft){throw 'Specify a DSpark draft with -Draft'}
if($StageWeights -and ($Role -ne 'Coordinator' -or $Mode -ne 'Layer')){
    throw 'Staging is for the Layer coordinator only'
}
function Get-USB4Route([ipaddress]$Other, [int]$RpcPort) {
    if(!$Other){throw 'Specify the other USB4 address with -Other'}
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
    return @{local=$local;remote=$remote;alias=$nic[0].InterfaceAlias}
}
if($Preview -and $Role -eq 'Peer'){throw 'Use -Check to check the peer route'}
if($Role -eq 'Coordinator' -and $Preview){
    $remote='<peer>'
}elseif($Role -ne 'Single'){
    $link=Get-USB4Route $Other $RpcPort
    $local=$link.local
    $remote=$link.remote
} elseif($Other -or $PSBoundParameters.ContainsKey('Mode') -or $Draft) {
    throw 'Single is the local Qwen4 preset. Omit -Other, -Mode and -Draft.'
}
$root=(Resolve-Path -LiteralPath $Bin).Path
if($Role -eq 'Peer'){
    $exe=(Get-Item -LiteralPath (Join-Path $root 'ggml-rpc-server.exe')).FullName
    if($Check){'Peer files and route OK';return}
    $rule='StrixHaloTP-'+[guid]::NewGuid().ToString('N')
    $priorCache=$env:STRIX_STREAM_CACHE
    try {
        $env:STRIX_STREAM_CACHE=if($StreamCache){'1'}else{'0'}
        New-NetFirewallRule -Name $rule -DisplayName $rule -LocalAddress $local -RemoteAddress $remote -InterfaceAlias $link.alias -Direction Inbound -Action Allow -Protocol TCP -LocalPort $RpcPort -Program $exe | Out-Null
        Write-Host "Temporary firewall rule $rule"
        & $exe -H $local -p $RpcPort -d ROCm0 -c
        if($LASTEXITCODE){throw "RPC exited with $LASTEXITCODE"}
    } finally {
        $env:STRIX_STREAM_CACHE=$priorCache
        Remove-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue
        if(Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue){Write-Warning "Remove leftover rule $rule"}
    }
} else {
    $exe=(Get-Item -LiteralPath (Join-Path $root 'llama-server.exe')).FullName
    if(!$Model){throw 'Specify the first GGUF shard with -Model'}
    $first=(Get-Item -LiteralPath $Model).FullName
    $options=@('-m',$first,'--host','127.0.0.1','--port','18085','-ngl','99',
               '-fit','off','-c','262144','-np','1','-b','256',
               '-ub','128','--jinja','--reasoning','off','-lv','4','--alias','tp-test')
    if($Role -eq 'Single'){
        $options+=@('-dev','ROCm0','-sm','layer','-ts','1','-lm','mmap','-lzm','auto','-fa','on','-ctk','f16','-ctv','f16')
    }else{
        $options+=@('--rpc',"$($remote):$RpcPort")
        if($Mode -eq 'Layer'){
            if($Placement -eq 'PeerFirst'){
                $options+=@('-dev','RPC0,ROCm0','-sm','layer','-ts','20,21')
            }else{
                $options+=@('-dev','ROCm0,RPC0','-sm','layer','-ts','55,45')
            }
            if($DirectIO){
                $options+=@('-lm','dio','-lzm','on','-fa','auto')
            }else{
                $options+=@('-lm','mmap','-lzm','auto','-fa','auto')
            }
        }else{
            $options+=@('-dev','ROCm0,RPC0','-sm','tensor','-ts','1,1','-ctk','f16','-ctv','f16','-lm','none','-lzm','on','-fa','on')
        }
    }
    if($Draft){
        if($Pipeline -and $Placement -eq 'PeerFirst' -and $DraftDepth -eq 3 -and !$AutoDraft){
            $options+=@('--spec-type','ngram-map-k,draft-dspark',
                        '--spec-ngram-map-k-size-n','5','--spec-ngram-map-k-size-m','3')
        }else{
            $options+=@('--spec-type','draft-dspark')
        }
        $options+=@('-md',(Get-Item -LiteralPath $Draft).FullName)
        if(!$AutoDraft){$options+=@('-devd','ROCm0')}
        $options+=@('-ngld','99','--spec-draft-n-max',"$DraftDepth")
        if($GateDraft){$options+=@('--spec-draft-p-min','0.5')}
    }
    if($Preview){return $options}
    if($Check){Write-Host "$Role command checked";return}
    $prior=$env:STRIX_STAGE_WEIGHTS
    $priorPipeline=$env:STRIX_RPC_PIPELINE
    try {
        $env:STRIX_RPC_PIPELINE=if($Pipeline){'1'}else{'0'}
        $env:STRIX_STAGE_WEIGHTS=if($StageWeights){'1'}else{'0'}
        & $exe @options
        if($LASTEXITCODE){throw "Server exited with $LASTEXITCODE"}
    } finally {
        $env:STRIX_RPC_PIPELINE=$priorPipeline
        $env:STRIX_STAGE_WEIGHTS=$prior
    }
}
