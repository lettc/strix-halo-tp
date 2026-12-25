#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Peer','Coordinator','Single')][string]$Role,
    [Parameter(Mandatory)][string]$Bin,
    [ipaddress]$Other,
    [ValidateSet('Layer','Tensor')][string]$Mode='Layer',
    [ValidateSet('PeerFirst','HostFirst')][string]$Placement='PeerFirst',
    [ValidateRange(1,5)][int]$DraftDepth=3,
    [switch]$DraftOnly,
    [switch]$GateDraft,
    [switch]$StageWeights,
    [switch]$StreamCache,
    [switch]$DirectIO,
    [switch]$Pipeline,
    [switch]$Index,
    [switch]$Prefetch,
    [switch]$ParallelAlloc,
    [switch]$PairTP,
    [switch]$NoDraft,
    [switch]$TPStore,
    [string]$StorePath,
    [switch]$AutoDraft,
    [string]$Model,
    [string]$Draft,
    [ValidateRange(1024,65535)][int]$RpcPort=50195,
    [switch]$Check,
    [switch]$Preview
)
$ErrorActionPreference='Stop'
if($TPStore){
    if($Role -eq 'Single' -or $StreamCache -or $Pipeline -or $StageWeights -or $DirectIO -or $AutoDraft -or $GateDraft -or $DraftOnly){
        throw 'TPStore requires a dedicated peer or tensor coordinator without layer options'
    }
    if($PSBoundParameters.ContainsKey('Mode') -and $Mode -ne 'Tensor'){throw 'TPStore requires tensor mode'}
    $Mode='Tensor'
    if($Draft -and !$PairTP){throw 'Use -PairTP for the DSpark preset or omit -Draft'}
}
if($PSBoundParameters.ContainsKey('StorePath') -and (!$TPStore -or [string]::IsNullOrWhiteSpace($StorePath))){
    throw 'StorePath requires -TPStore and a nonempty directory'
}
if($NoDraft -and (!$PairTP -or $Role -ne 'Coordinator' -or $Draft -or $PSBoundParameters.ContainsKey('DraftDepth'))){
    throw 'NoDraft requires the PairTP coordinator and excludes Draft and DraftDepth'
}
if($PairTP){
    if($Role -eq 'Single' -or $StreamCache -or $Pipeline -or $StageWeights -or $DirectIO -or $AutoDraft -or $GateDraft){
        throw 'PairTP requires the dedicated peer or tensor coordinator preset'
    }
    if($Role -eq 'Coordinator'){
        if($Mode -ne 'Tensor' -or (!$NoDraft -and !$Draft) -or ($PSBoundParameters.ContainsKey('DraftDepth') -and $DraftDepth -ne 5)){
            throw 'PairTP requires -Mode Tensor with -NoDraft or a depth-5 DSpark file via -Draft'
        }
        $DraftDepth=5
    }elseif($Draft){throw 'Supply the draft on the coordinator only'}
}
function Invoke-TestExecutable([string]$File,[string[]]$Arguments){
    $priorValues=@{}
    try{
        if($PairTP -or $TPStore){
            $settings=@{STRIX_RPC_GATHER='1';GGML_CUDA_DISABLE_GRAPHS='1'}
            $settings.STRIX_TP_FULL=if($TPStore){'1'}else{$null}
            $settings.STRIX_TP_STORE=$null
            if($TPStore -and $Role -eq 'Peer'){
                $settings.STRIX_STREAM_CACHE='1'
                if($StorePath){
                    $settings.LLAMA_CACHE=& "$PSScriptRoot\Manage-TPStore.ps1" -Role Peer -StorePath $StorePath -Initialize
                }
            }
            if($Role -eq 'Coordinator'){
                if($TPStore){
                    $path=if($StorePath){
                        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StorePath)
                    }else{
                        Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'StrixTPv2'
                    }
                    $settings.STRIX_TP_STORE=[IO.Directory]::CreateDirectory($path).FullName
                    Write-Host 'TP cache enabled. Check free space on both PCs before loading a new model.'
                }
                $settings+=@{STRIX_TP_ADVANCE='1';STRIX_TP_DUPLEX='1';STRIX_TP_LEAVES='1';STRIX_TP_POLL='1'}
                if($PairTP){
                    $settings+=@{LLAMA_DFLASH_DEV='0';STRIX_TP_ROWS42='1';STRIX_TP_BALANCE='1'}
                }
            }
            foreach($key in $settings.Keys){
                $priorValues[$key]=[Environment]::GetEnvironmentVariable($key,'Process')
                [Environment]::SetEnvironmentVariable($key,$settings[$key],'Process')
            }
        }
        & $File @Arguments
        if($LASTEXITCODE){throw "$Role exited with $LASTEXITCODE"}
    }finally{
        foreach($key in $priorValues.Keys){
            [Environment]::SetEnvironmentVariable($key,$priorValues[$key],'Process')
        }
    }
}
if($Pipeline -and !$DirectIO){throw 'Pipeline requires -DirectIO on the Layer coordinator'}
if($Index -and !$Pipeline){throw 'Index requires -Pipeline'}
if($Prefetch -and !$Index){throw 'Prefetch requires -Index'}
if($ParallelAlloc -and !$Prefetch){throw 'ParallelAlloc requires -Prefetch'}
if($DraftOnly -and (!$Draft -or !$Pipeline)){throw 'DraftOnly requires -Draft and -Pipeline'}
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
        Invoke-TestExecutable $exe @('-H',$local,'-p',"$RpcPort",'-d','ROCm0','-c')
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
            $loadMode=if($PairTP -or $TPStore){'dio'}else{'none'}
            $options+=@('-dev','ROCm0,RPC0','-sm','tensor','-ts','1,1','-ctk','f16','-ctv','f16','-lm',$loadMode,'-lzm','on','-fa','on')
        }
    }
    if($NoDraft){$options+=@('--spec-type','none')}
    if($Draft){
        if($Pipeline -and $Placement -eq 'PeerFirst' -and $DraftDepth -eq 3 -and !$AutoDraft -and !$DraftOnly){
            $options+=@('--spec-type','ngram-map-k,draft-dspark',
                        '--spec-ngram-map-k-size-n','5','--spec-ngram-map-k-size-m','3')
        }else{
            $options+=@('--spec-type','draft-dspark')
        }
        $options+=@('-md',(Get-Item -LiteralPath $Draft).FullName)
        if(!$AutoDraft){$options+=@('-devd','ROCm0')}
        $options+=@('-ngld','99','--spec-draft-n-max',"$DraftDepth")
        if($GateDraft){$options+=@('--spec-draft-p-min','0.5')}
        if($PairTP){$options+=@('--spec-draft-p-min','0')}
    }
    if($Preview){return $options}
    if($Check){Write-Host "$Role command checked";return}
    $prior=$env:STRIX_STAGE_WEIGHTS
    $priorPipeline=$env:STRIX_RPC_PIPELINE
    $priorIndex=$env:STRIX_RPC_INDEX
    $priorPrefetch=$env:STRIX_RPC_PREFETCH
    $priorAlloc=$env:STRIX_RPC_ALLOC
    try {
        $env:STRIX_RPC_INDEX=if($Index){
            $path=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'StrixIndexV1'
            [IO.Directory]::CreateDirectory($path).FullName
        }else{$null}
        $env:STRIX_RPC_PREFETCH=if($Prefetch){'1'}else{'0'}
        $env:STRIX_RPC_ALLOC=if($ParallelAlloc){'1'}else{'0'}
        $env:STRIX_RPC_PIPELINE=if($Pipeline){'1'}else{'0'}
        $env:STRIX_STAGE_WEIGHTS=if($StageWeights){'1'}else{'0'}
        Invoke-TestExecutable $exe $options
    } finally {
        $env:STRIX_RPC_PIPELINE=$priorPipeline
        $env:STRIX_RPC_INDEX=$priorIndex
        $env:STRIX_RPC_PREFETCH=$priorPrefetch
        $env:STRIX_RPC_ALLOC=$priorAlloc
        $env:STRIX_STAGE_WEIGHTS=$prior
    }
}
