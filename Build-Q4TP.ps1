#Requires -Version 7.2
# Build b12973 test libraries without replacing any installed library.
[CmdletBinding()]
param([ValidateSet('Tensor','Layer','PeerStream','Pipeline','Index','TPHost','TPPeer')][string]$Variant='Tensor',
      [string]$SourceArchive,[ValidateRange(1,64)][int]$Jobs=6)
$ErrorActionPreference='Stop'
if($SourceArchive){$SourceArchive=(Get-Item -LiteralPath $SourceArchive).FullName}
$vswhere="${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs=& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if(!$vs){throw 'Visual Studio x64 compiler missing'}
$work=Join-Path $env:TEMP ('Q4TP-build-'+[guid]::NewGuid().ToString('N').Substring(0,10))
New-Item -ItemType Directory -Path $work|Out-Null
$oldPath=$env:Path
$oldVC=$env:VCQ4
Push-Location $work
try{
    $env:VCQ4="$vs\VC\Auxiliary\Build\vcvars64.bat"
    $env:Path="$vs\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin;$vs\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja;$env:Path"
    if($SourceArchive){
        Copy-Item -LiteralPath $SourceArchive -Destination src.tar.gz
    }else{
        curl.exe --proto '=https' --proto-redir '=https' -fsSL https://codeload.github.com/ggml-org/llama.cpp/tar.gz/refs/tags/b12973 -o src.tar.gz
        if($LASTEXITCODE){throw 'b12973 download failed'}
    }
    if((Get-FileHash src.tar.gz).Hash -ne 'AA3A3654BAE960F9F2FDDDB8031AD5F10F688432685BF6046D2F0407AD581442'){throw 'b12973 archive digest mismatch'}
    tar.exe -xf src.tar.gz
    if($LASTEXITCODE){throw 'extract failed'}
    $diff=switch($Variant){
        'Layer' {'layer-stage.patch'}
        'PeerStream' {'peer-stream.patch'}
        'Pipeline' {'rpc-pipeline.patch'}
        'Index' {'rpc-pipeline.patch';'rpc-index.patch';'rpc-alloc.patch'}
        'Tensor' {'q4-tp-overlap.patch'}
        'TPHost' {'rpc-pipeline.patch';'rpc-index.patch';'rpc-alloc.patch';'q4-tp-overlap.patch';'rpc-gather.patch';'tp-dspark.patch'}
        'TPPeer' {'peer-stream.patch';'rpc-gather.patch'}
    }
    $target=switch($Variant){
        'PeerStream' {'ggml-rpc'}
        'Pipeline' {'llama'}
        'Index' {'ggml-rpc';'llama'}
        'TPHost' {'ggml-base';'ggml-rpc';'llama'}
        'TPPeer' {'ggml-rpc'}
        default {'ggml-base'}
    }
    foreach($part in $diff){
        git -c core.autocrlf=false -C llama.cpp-b12973 apply "$PSScriptRoot\$part"
        if($LASTEXITCODE){throw "source patch failed for $part"}
    }
    if($Variant -eq 'TPHost'){
        # Reuse the peer's bounded Windows file reader without changing the coordinator's RPC protocol.
        git -c core.autocrlf=false -C llama.cpp-b12973 apply --include=ggml/src/ggml-rpc/strix-stream.h "$PSScriptRoot\peer-stream.patch"
        if($LASTEXITCODE){throw 'TP cache reader patch failed'}
        Copy-Item -LiteralPath "$PSScriptRoot\tp-cache.h" -Destination llama.cpp-b12973\src\tp-cache.h
        git -c core.autocrlf=false -C llama.cpp-b12973 apply "$PSScriptRoot\tp-store.patch"
        if($LASTEXITCODE){throw 'TP coordinator cache patch failed'}
    }
    if($Variant -eq 'TPPeer'){
        git -c core.autocrlf=false -C llama.cpp-b12973 apply "$PSScriptRoot\tp-store-peer.patch"
        if($LASTEXITCODE){throw 'TP peer cache patch failed'}
    }
    $build='call "%VCQ4%" >nul && cmake -S llama.cpp-b12973 -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DGGML_BACKEND_DL=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DGGML_RPC=ON -DGGML_CCACHE=OFF >config.log 2>&1 && cmake --build build --target @TARGET@ -j 6 >build.log 2>&1'.Replace('@TARGET@',($target -join ' '))
    & cmd.exe /d /c ($build.Replace('-j 6',"-j $Jobs"))
    if($LASTEXITCODE){throw "Build failed, see $work"}
    if($Variant -in 'PeerStream','TPPeer'){
        Copy-Item -LiteralPath "$PSScriptRoot\tests\stream.cpp" -Destination "$work\stream.cpp"
        & cmd.exe /d /c 'call "%VCQ4%" >nul && cl.exe /nologo /EHsc /O2 /std:c++17 /Illama.cpp-b12973\ggml\src\ggml-rpc stream.cpp && stream.exe'
        if($LASTEXITCODE){throw "Peer cache read test failed, see $work"}
    }
    if($Variant -in 'Index','TPHost'){
        Copy-Item -LiteralPath "$PSScriptRoot\tests\index.cpp" -Destination "$work\index.cpp"
        & cmd.exe /d /c 'call "%VCQ4%" >nul && cl.exe /nologo /EHsc /O2 /std:c++17 /D_CRT_SECURE_NO_WARNINGS /Illama.cpp-b12973\src index.cpp && index.exe'
        if($LASTEXITCODE){throw "Index test failed, see $work"}
    }
    if($Variant -eq 'TPHost'){
        Copy-Item -LiteralPath "$PSScriptRoot\tests\tp-store.cpp" -Destination "$work\tp-store.cpp"
        & cmd.exe /d /c 'call "%VCQ4%" >nul && cl.exe /nologo /EHsc /O2 /std:c++17 /D_CRT_SECURE_NO_WARNINGS /Illama.cpp-b12973\src tp-store.cpp && tp-store.exe'
        if($LASTEXITCODE){throw "TP cache test failed, see $work"}
    }
    foreach($lib in $target){Get-FileHash "$work\build\bin\$lib.dll"|Format-List}
}finally{
    Pop-Location
    $env:Path=$oldPath
    $env:VCQ4=$oldVC
}
