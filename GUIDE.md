# Run on two Windows PCs

[Overview](README.md) · [中文](README.zh-CN.md) · [Results](RESULTS.md)

## Choose a preset

Run `pwsh -NoProfile -File ./Test-Offline.ps1` to check argument generation, mock responses, data files and relative links without a model or any network setup.

**Qwen4 on one machine.** Use the original Windows ROCm b12973 directory and the first UD-Q4_K_XL shard on that PC. No USB4, firewall changes, second PC or patched DLL are needed. Run in PowerShell 7.2+ from the repository.

```powershell
$bin = Read-Host 'Local b12973 directory'
$first = Read-Host 'Qwen4 first GGUF'
.\Start-USB4.ps1 -Role Single -Bin $bin -Model $first
```

**DeepSeek on two machines.** Start the [streaming peer](#optional-peer-cache-reader) first. Use the [coordinator pipeline](#coordinator-pipeline) for the baseline or the [indexed coordinator](#coordinator-index) for faster repeat starts. The peer handles the first group of layers. The final layers and the separate DSpark draft share the coordinator GPU.

```powershell
$bin = Read-Host 'Coordinator b12973 directory'
$peerIP = Read-Host 'Peer USB4 IPv4'
$first = Read-Host 'DeepSeek first GGUF'
$draftFile = Read-Host 'DSpark Q8_0 GGUF'
.\Start-USB4.ps1 -Role Coordinator -Mode Layer -Bin $bin -Other $peerIP -Model $first -Draft $draftFile -DraftDepth 3 -Placement PeerFirst -DirectIO -Pipeline
```

Omit `-Pipeline` on a stock coordinator or to run the same patched DLL with the pipeline disabled. To reproduce the draft placement test, use the stock coordinator, keep `-DirectIO`, omit `-Pipeline` and add `-AutoDraft`. This lets llama.cpp place DSpark by omitting `-devd ROCm0`. Check both model buffer sizes in the server log. Moving draft weights can cause a cache miss on the first launch.

`-DirectIO` selects `-lm dio -lzm on`. Check for `init_direct_io` on each GGUF, `load_mode = dio`, lazy loading of the large embedding tensor and the intended context size. Windows may fall back to buffered reads on unsupported storage. To reproduce the earlier staged run use a separate [Layer build](#optional-coordinator-builds) and replace `-DirectIO` with `-StageWeights`. Never enable both. Use the [stock peer](#peer) for the original control or the streaming peer to isolate the reader change.

To reproduce the earlier draft depth tests, use the stock coordinator with `-DirectIO` and omit `-Pipeline`. Restart both processes for each row. Change only the draft arguments.

| Test | Coordinator draft arguments |
|---|---|
| No draft | Omit both `-Draft` and `-DraftDepth` |
| Depth 3 | `-Draft $draftFile -DraftDepth 3` |
| Depth 5 | `-Draft $draftFile -DraftDepth 5` |
| Depth 5 with confidence cutoff | `-Draft $draftFile -DraftDepth 5 -GateDraft` |

The [DSpark Q8_0 file](https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF/blob/main/dspark/README.md) is the optional drafter extracted from this checkpoint. Our b12973 experiments set `-devd ROCm0` on this particular peer-first split, which places the output on the coordinator. The model packager recommends automatic device selection in general. Avoid assuming this placement works on other splits or versions. `-GateDraft` passes `--spec-draft-p-min 0.5` to the confidence head on the tested draft. Verify the startup log and acceptance counts.

In a second shell use `.\Benchmark.ps1 -ModelAlias tp-test -Coding -Soak -PrintAnswers` once per launch. This sends three coding-suite requests, six office requests and one [Python rename](coding/rename.txt). The last check compares the trimmed response with the expected edit after normalizing line endings. Each HTTP request has a fresh chat history. The server can still reuse prompt cache. See [coding checks](#coding-checks) for manual verification.

The recommended pipeline with peer-first layers and a local depth-3 draft now runs `ngram-map-k,draft-dspark`. Look for both implementations in the startup log and check for a key length of 5 and a value length of 3. No additional model or library is required. Use [the previous revision](https://github.com/lettc/strix-halo-tp/tree/2aac7b6) for the original nine-request runs. To reproduce the ten-request baseline, use that revision's launcher with the current benchmark and the same pipeline DLL.

For either preset, run `.\Benchmark.ps1 -ModelAlias tp-test -Soak -PrintAnswers` in another shell after the server reports ready. Stop the server before switching configurations. The HTTP endpoint is local to that machine. Add `-Preview` to the Single or Coordinator command to print the arguments without touching the network or starting a process.

**Change since the first release** — Coordinator now defaults to Layer with `-Placement PeerFirst` (`RPC0,ROCm0`, split weights `20,21`). Select `-Placement HostFirst` for the previous layer preset (`ROCm0,RPC0`, `55,45`). For a stock control use the original coordinator directory and omit `-StageWeights`. The stock DLL ignores the staging variable. Check for `Strix staging` in the modified server log. Use `-Mode Tensor` explicitly for the original TP experiment.

## DeepSeek tensor parallelism with DSpark

Choose this experiment for sustained generation on the coding pair. The [indexed layer preset](#coordinator-index) has much lower startup traffic. Read [hardware requirements](#hardware-and-prerequisites) and the [peer precautions](#peer) before starting. Use two separate test copies of the full Windows ROCm b12973 distribution. Keep the original installation intact. The scripts require PowerShell 7.2 or later.

Build from the repository with the MSVC x64 toolchain on one Windows machine. Both commands verify the b12973 source archive. The last lines print the **new DLL paths and hashes**. Copy only the named libraries to the matching test copy, preserving its other ROCm dependencies.

```powershell
.\Build-Q4TP.ps1 -Variant TPPeer
.\Build-Q4TP.ps1 -Variant TPHost
```

| Test copy | Files to replace | Build |
|---|---|---|
| Peer | `ggml-rpc.dll` | TPPeer |
| Coordinator | `ggml-base.dll`, `ggml-rpc.dll`, `llama.dll` | TPHost |

Use a trusted, isolated USB4 link. In an elevated shell on the peer, run the following and leave it running.

```powershell
$peerBin = Read-Host 'Peer test directory'
$coordinatorIP = Read-Host 'Coordinator USB4 IPv4'
.\Start-USB4.ps1 -Role Peer -Bin $peerBin -Other $coordinatorIP -PairTP
```

On the coordinator use all six UD-IQ2_XXS shards in the same directory and the matching DSpark Q8_0 file. Enter the first shard as the model path. Use `-Preview` to inspect the coordinator arguments without connecting.

```powershell
$test = Read-Host 'Coordinator test directory'
$peerIP = Read-Host 'Peer USB4 IPv4'
$first = Read-Host 'First DeepSeek V4.1 Flash 1214 GGUF shard'
$draftFile = Read-Host 'Matching DSpark Q8_0 GGUF'
.\Start-USB4.ps1 -Role Coordinator -Mode Tensor -PairTP -Bin $test -Other $peerIP -Model $first -Draft $draftFile
```

Once ready, run `./Benchmark.ps1 -ModelAlias tp-test -Coding -PrintAnswers` in another shell on the coordinator. Follow the [coding checks](#coding-checks). Compare the sum of the two output token counts minus two, divided by the sum of their decode times in seconds. [Measurements and limitations](TP.md) include the model load time separately.

`-PairTP` selects a local five-position DSpark draft, minimum draft probability 0, direct I/O, lazy table loading, equal TP, F16 KV, one slot and 262144 context. It turns off HIP graph replay on both machines. The indexed prefetch path is for layer splitting. Use separate test directories and restart both processes when switching configurations. To roll back, stop the coordinator, stop the peer and use your original b12973 directories without `-PairTP`. See [shutdown](#shutdown-and-rollback).

### Cache TP weights across starts

Rebuild **both** TP variants above and install the four matching DLLs in the test copies. Reserve at least 90 GB free per SSD for this checkpoint, in addition to the GGUFs and any existing caches. Use private local NTFS storage with USN support on the coordinator. Keep the original GGUFs. Preparation can take longer than a normal load.

Start the peer first, then the coordinator, with the variables from the previous section. Keep the peer on the isolated link.

```powershell
# Peer, elevated
.\Start-USB4.ps1 -Role Peer -PairTP -TPStore -Bin $peerBin -Other $coordinatorIP

# Coordinator
.\Start-USB4.ps1 -Role Coordinator -Mode Tensor -PairTP -TPStore -Bin $test -Other $peerIP -Model $first -Draft $draftFile
```

The coordinator writes to `%LOCALAPPDATA%\StrixTPv2` by default. Add `-StorePath $path` on the coordinator to use a dedicated directory on another SSD. The peer uses the existing RPC disk cache. Keep both paths and user accounts consistent across launches. Look for `TP store final` in the coordinator log. The first run builds eligible entries. On the next start, check the hit count and run the [coding checks](#coding-checks). The measured checkpoint had 360 hits on a complete reload. See [timings and storage constraints](TP.md#cached-tp-restarts).

Only use trusted weights and private cache directories. The manifest checksum covers metadata. A same-size corrupt peer file can still be accepted. If in doubt, stop both programs, omit `-TPStore` on both and use a known-good model and fresh RPC cache. To reclaim coordinator space, remove only the dedicated TP cache while stopped. The peer cache may be shared with other runs.

## Coding checks

Use a fresh server with either preset. Run the [prompts](coding/prompts.json) in a second PowerShell.

```powershell
.\Benchmark.ps1 -ModelAlias tp-test -Coding -PrintAnswers
```

After a math warmup this sends two separate requests with a 768-token limit. For code, `basic_check` checks nonempty output and a normal stop. `plain_format` is a heuristic for obvious formatting problems. Neither verifies correctness. No generated code runs automatically.

Read both replies. Record formatting failures and any competing answers separately. Save the exact reviewed Python function as `solution.py` and a single reviewed SQLite statement as `report.sql` under `local`. If there are multiple blocks, test each separately. Never run untrusted output. Use an isolated disposable environment with no credentials or network access. Python's `-I -S` flags do not sandbox code. With Python 3.10+ run

```powershell
python -I -S coding/verify.py --reviewed local/solution.py local/report.sql
```

The script executes the Python file and runs the query against in-memory SQLite fixtures. A mismatch produces a nonzero exit code. See [observed results](RESULTS.md#coding).

## Hardware and prerequisites

- Two trusted, isolated Ryzen AI Max+ 395 machines with Radeon 8060S graphics, 128 GiB unified memory each. Both test hosts had 96 GiB reserved for graphics. The scripts leave the memory split alone.
- One direct USB4 cable. We used IPv4 MTU 9000 during benchmarking. The public scripts leave MTU unchanged. Close other GPU workloads and keep both PCs powered.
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

## Coordinator index

Build in a fresh directory with PowerShell 7.2+, Visual Studio C++ and an NTFS temporary directory with readable USN records.

```powershell
.\Build-Q4TP.ps1 -Variant Index
```

For offline rebuilds pass `-SourceArchive` with the full path to a previous b12973 `src.tar.gz`. The script verifies its SHA-256 before extraction. Use `-Jobs` to adjust the default six parallel build jobs. The build applies [the pipeline](rpc-pipeline.patch) first, then [the index extension](rpc-index.patch), and runs [the record tests](tests/index.cpp).

Copy **both** printed files, `llama.dll` and `ggml-rpc.dll`, into a separate copy of the b12973 **coordinator** installation. Keep the streaming peer unchanged. Start both roles as above. On the coordinator use the new directory with `-DirectIO -Pipeline -DraftOnly`, then add the switches below. The draft-only switch disables n-gram lookup for timing comparisons. The model and draft both stay enabled.

| Coordinator switches added | Action |
|---|---|
| None | Pipeline with the local index disabled |
| `-Index` | Populate missing records or reuse verified records in loading order |
| `-Index -Prefetch` | Probe existing records on one worker during local loading, then join before processing the peer context |
| `-Index -Prefetch -ParallelAlloc` | Also reserve the independent peer buffer concurrently with the local GPU allocation |

The Index build also applies [the allocation patch](rpc-alloc.patch). The allocation worker runs only for eligible direct-I/O loads and skips mapped, lazy or view-backed contexts. Confirm `Strix allocation` in the coordinator log. The local lead is time until the loader requests the peer allocation result. The join time is any additional wait at that point.

Use a fresh build directory after changing the loader header. A stale object compiled with the previous layout can cause a crash while finishing the load. The supplied builder uses a new directory on every invocation.

Use a trusted, private, immutable model directory and trusted peer cache. Versioned records in `%LOCALAPPDATA%\StrixIndexV1` contain file identity, timestamps, USN, byte range, RPC key and a checksum. The checksum detects damaged records. Anyone with write access could forge one. FNV remains the upstream cache key. Always verify downloaded model files independently. Disable indexing when changing weights or diagnosing a suspect peer cache.

Only eligible contiguous RPC weights take the fast path. Unavailable identity data, busy files, changed records, absent extensions and peer misses fall back to normal reads. The peer still reads its own weights. Check the logged `Strix index` hits and bytes skipped, plus `Strix prefetch` hits and join time. To roll back, use the prior directory and omit both index switches.

## Coordinator pipeline

Prepare a separate copy of the complete b12973 coordinator installation. Build the coordinator library in PowerShell from this repository.

```powershell
pwsh -NoProfile -File .\Build-Q4TP.ps1 -Variant Pipeline
```

Copy only the printed **llama.dll** into the test directory beside `llama-server.exe`. Keep all the other b12973 libraries in that directory unchanged. Use this directory as `$bin` in the DeepSeek command above. The [source patch](rpc-pipeline.patch) applies to the coordinator alone. The peer uses its own independent `ggml-rpc.dll` cache reader. Test the copy with `llama-server.exe --list-devices` before loading weights.

`-Pipeline` sets `STRIX_RPC_PIPELINE=1` for the coordinator process. Confirm `Strix RPC pipeline: 122 weights, 5 slots` in the log for this model and placement. The count can vary with the weights. A stock DLL ignores the environment variable. A direct read fallback or disabled pipeline can also prevent this line from appearing.

The five slots can reserve up to 7.5 GiB in temporary host buffers in addition to any serial staging buffer. Check available memory and Windows commit headroom. If this is tight, omit `-Pipeline` or use the original directory. The loader can drain slots and retry serially on a null buffer allocation or worker creation error. This does not protect against every kind of allocation failure. Use a trusted dedicated link and close other GPU workloads.

For the historical paired comparison use the previous revision's scripts with the same rebuilt DLL throughout. First populate the peer cache for this split. Relaunch both processes for each trial, alternating `-Pipeline` on, off, on. Run `.\Benchmark.ps1 -ModelAlias tp-test -Coding -Soak -PrintAnswers` once per trial and compare all answers. Do not sum the repeated launch times in the CSV.

## Optional coordinator builds

On the PC holding the GGUF, start PowerShell from this repository. The build creates a temporary directory, verifies the pinned upstream source archive, applies the patch and builds only `ggml-base.dll`. The original executable and its other libraries come from the b12973 release.

```powershell
# Pick one per clean copy
pwsh -NoProfile -File .\Build-Q4TP.ps1 -Variant Layer
# Or for TP
pwsh -NoProfile -File .\Build-Q4TP.ps1 -Variant Tensor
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

On the peer, use elevated PowerShell for the temporary firewall rule. For the stock control use the original b12973 directory. Each prompt asks for the **other PC's** USB4 address.

```powershell
$stock = Read-Host 'Peer b12973 directory'
$coordinatorIP = Read-Host 'Coordinator USB4 IPv4'
.\Start-USB4.ps1 -Role Peer -Bin $stock -Other $coordinatorIP -Check
.\Start-USB4.ps1 -Role Peer -Bin $stock -Other $coordinatorIP
```

The peer listens on its USB4 address, TCP port 50195. The script restricts the temporary rule to the selected adapter, executable, port and peer pair. The `-c` option enables the upstream disk cache. Check disk space on both machines. For the large model the cache alone can consume tens of GB.

## Optional peer cache reader

Use a separate copy of the stock b12973 peer installation. On the build machine, run

```powershell
pwsh -NoProfile -File .\Build-Q4TP.ps1 -Variant PeerStream
```

This applies [peer-stream.patch](peer-stream.patch), builds the RPC module and runs [a byte comparison](tests/stream.cpp) on temporary files. Install only the resulting **ggml-rpc.dll** in the peer test copy. Keep the peer's original ggml-base.dll. On the peer start the test copy with

```powershell
$peerTest = Read-Host 'Peer test directory'
$coordinatorIP = Read-Host 'Coordinator USB4 IPv4'
.\Start-USB4.ps1 -Role Peer -Bin $peerTest -Other $coordinatorIP -StreamCache
```

Use the same Windows account, disk cache and layer placement between runs. The flag sets `STRIX_STREAM_CACHE=1` for the peer process. Confirm `Strix streamed` lines on the peer during a repeat load. A stock DLL ignores this setting. The fast path is for complete, contiguous ROCm weights, 32 MiB to 2 GiB and aligned to 4 KiB. Four outstanding 8 MiB reads share a 32 MiB buffer pool. The upstream cache key and network protocol stay unchanged. The reader requests retransmission on a missing file, size mismatch or I/O error. It relies on the upstream cache contents and cannot detect same-size corruption. Use only a trusted local cache. Unsupported storage may cause repeated misses. Omit the flag or return to the stock copy to disable.

## TP coordinator and benchmark

In a separate PowerShell on the coordinator, from this repository:

```powershell
$test = Read-Host 'Patched b12973 directory'
$peerIP = Read-Host 'Peer USB4 IPv4'
$first = Read-Host 'Full path to first GGUF'
.\Start-USB4.ps1 -Role Coordinator -Mode Tensor -Bin $test -Other $peerIP -Model $first -Check
.\Start-USB4.ps1 -Role Coordinator -Mode Tensor -Bin $test -Other $peerIP -Model $first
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
