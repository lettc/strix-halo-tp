# Run on two Windows PCs

[Overview](README.md) · [中文](README.zh-CN.md) · [Results](RESULTS.md)

## Hardware and prerequisites

- Two trusted, isolated Ryzen AI Max+ 395 machines with Radeon 8060S graphics, 128 GiB unified memory each. Both test hosts had 96 GiB reserved for graphics. The scripts leave the memory split alone.
- One direct USB4 cable. We used a 20 Gbit/s link and IPv4 MTU 9000 during benchmarking. The public scripts leave MTU unchanged. Close other GPU workloads and keep both PCs powered.
- Windows, PowerShell 7.2+, Git, curl and tar. On the build machine install Visual Studio Build Tools with Desktop development with C++, MSVC x64, Windows SDK, CMake and Ninja. Verify that Git, curl and tar are on PATH.
- The [upstream b12973 release](https://github.com/ggml-org/llama.cpp/releases/tag/b12973), file `llama-b12973-bin-win-rocm-10.0-x64.zip`. Use matching binaries and working ROCm dependencies on both machines. Check the release digest. Keep your working installation intact. DLLs from other releases may not be ABI compatible.

Use the same version on both PCs. Run these inside the unpacked directory on each machine.

```powershell
.\llama-server.exe --version
.\llama-server.exe --list-devices
Get-NetAdapter | Where-Object InterfaceDescription -like '*USB4*P2P*' |
  Format-Table Name, Status, LinkSpeed, ifIndex
Get-NetIPAddress -AddressFamily IPv4 -AddressState Preferred |
  Format-Table InterfaceAlias, InterfaceIndex, IPAddress
```

Confirm a `ROCm0` GPU, one active USB4 P2P adapter and distinct link-local IPv4 addresses on the cable. If these checks fail, resolve the adapter or ROCm setup first. Recheck addresses if you change cables. Both machines should already have an operational network stack.

## Coordinator build

On the PC holding the GGUF, start PowerShell from this repository. The build creates a temporary directory, verifies the pinned upstream source archive, applies the patch and builds only `ggml-base.dll`. The original executable and its other libraries come from the b12973 release.

```powershell
pwsh -NoProfile -File .\Build-Q4TP.ps1
```

Copy the entire working b12973 installation, including ROCm data directories, to a separate test directory. Place the new DLL printed by the build in the **test copy** beside `llama-server.exe`, replacing that copy's `ggml-base.dll`. Verify `--list-devices` in the copy. Keep the unmodified installation for the control run and rollback. Do not install this DLL system-wide.

Use one model you have obtained and verified independently. The entire set of shards must be present on the coordinator. Supply the first shard to the script.

| Model | Tested files |
|---|---|
| Qwen4-35B-A3B | UD-Q4_K_XL, 2 parts, first file `Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf` |
| [DeepSeek-V4.1-Flash-1214](https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF) | UD-IQ2_XXS, 6 parts, first file `DeepSeek-V4.1-Flash-1214-UD-IQ2_XXS-00001-of-00006.gguf` |
| Optional [DSpark draft](https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF/blob/main/dspark/README.md) | `dspark-DeepSeek-V4.1-Flash-1214-Q8_0.gguf` for this DeepSeek checkpoint only |

## Peer

Read the [upstream RPC warning](https://github.com/ggml-org/llama.cpp/blob/b12973/tools/rpc/README.md). Only use a dedicated link between trusted test PCs. RPC has no application-level authentication. Check for pre-existing broad allow rules. Never approve a broad firewall exception.

On the peer, use elevated PowerShell for the temporary firewall rule. Use the original b12973 directory. Each prompt asks for the **other PC's** USB4 address.

```powershell
$stock = Read-Host 'Peer b12973 directory'
$coordinatorIP = Read-Host 'Coordinator USB4 IPv4'
.\Start-USB4.ps1 -Role Peer -Bin $stock -Other $coordinatorIP -Check
.\Start-USB4.ps1 -Role Peer -Bin $stock -Other $coordinatorIP
```

The peer listens on its USB4 address, TCP port 50195. The script restricts the temporary rule to the selected adapter, executable, port and peer pair. The `-c` option enables the upstream disk cache. Check disk space on both machines. For the large model the cache alone can consume tens of GB.

## Coordinator and benchmark

In a separate PowerShell on the coordinator, from this repository:

```powershell
$test = Read-Host 'Patched b12973 directory'
$peerIP = Read-Host 'Peer USB4 IPv4'
$first = Read-Host 'Full path to first GGUF'
.\Start-USB4.ps1 -Role Coordinator -Bin $test -Other $peerIP -Model $first -Check
.\Start-USB4.ps1 -Role Coordinator -Bin $test -Other $peerIP -Model $first
```

The server listens on loopback port 18085. For the optional DeepSeek draft run, stop the coordinator and restart the peer before repeating the coordinator command with `-Draft $draftFile`. Supply a full path in `$draftFile`. The test used `--spec-type draft-dspark` and three draft tokens. Check the log for accepted draft tokens.

Once the model is ready, open a second PowerShell on the coordinator.

```powershell
.\Benchmark.ps1 -ModelAlias tp-test -PrintAnswers
.\Benchmark.ps1 -ModelAlias tp-test -Soak -PrintAnswers
```

Use a fresh server for each comparable measurement. Inspect answers and finish reasons before comparing timings. The simple checks can miss semantic errors. To reproduce the stock control, rerun with the original coordinator directory and the same loader flags. Restart the peer between configurations. The launcher sets `-dev ROCm0,RPC0 -sm tensor -ts 1,1 -lm none -lzm on -ctk f16 -ctv f16 -fa on -c 262144`. Do not disable lazy loading of the large DeepSeek embedding table.

## Shutdown and rollback

Stop the coordinator with Ctrl+C, then the peer. Check that both processes have exited. After abnormal termination, inspect the specific firewall rule name printed at peer startup with `Get-NetFirewallRule -Name 'StrixHaloTP-*'`. Remove only a confirmed leftover test rule using its exact name. Restart with the original directory to roll back. The launchers do not manage persistent services.

The measurements came from an internal harness with the same inference settings. These standalone wrappers omit private orchestration and are provided for reproduction. The public build was tested on Windows. The public launch workflow still needs independent hardware validation.
