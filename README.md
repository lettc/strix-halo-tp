# Strix Halo TP

**One or two Ryzen AI Max+ 395 PCs, Windows and ROCm.** Run Qwen4 locally or split DeepSeek across two GPUs over USB4. Includes separate experimental llama.cpp patches for reading the RPC cache, loading mapped weights and tensor parallelism (TP).

[中文说明](README.zh-CN.md) · [Reproduction guide](GUIDE.md) · [Measurements](RESULTS.md) · [CSV](results.csv) · [Patch](q4-tp-overlap.patch)

## Automatic TP cache without a draft model

Use `-TPStore` on both PCs and point `-Model` to the GGUF or first shard. The loader prepares eligible partitions on the first run and checks existing entries when you switch back. Keep the original model. This requires the TPHost and TPPeer builds, a compatible tensor-parallel model and extra disk space. The first load may be slower. DeepSeek with DSpark keeps its existing paired command.

[Draft-free commands](GUIDE.md#tp-cache-without-a-draft-model) · [Inspect storage and preview cleanup](GUIDE.md#inspect-and-prune-the-tp-store)

| Model | Store off (s) | Prepare (s) | Reload after switch (s) | Off TX (GB) | Reload TX (GB) | Hits |
|---|---:|---:|---:|---:|---:|---:|
| Qwen3.6-27B | 22.20 | 26.86 | 13.68 | 4.43 | 2.27 | 257/257 |
| Qwen4-35B-A3B | 23.40 | 99.67 | 9.03 | 12.12 | 1.22 | 161/161 |

In [six launches](tp-models.csv) on the two 395s, we alternated a dense Qwen3.6 UD-Q4_K_XL and a Qwen4 MoE UD-Q4_K_XL in one store. Each model returned the same arithmetic and purchase-quote answers across all three conditions. Both processes restarted between trials. See [measurement conditions](GUIDE.md#draft-free-measurements) before extrapolating.

## DeepSeek on two 395s

**DSpark increased layer throughput from 12.53 to 27.75 tokens/s (2.22×) at depth 3 and TP from 13.54 to 36.63 tokens/s (2.71×) at depth 5.** Each configuration ran three pairs of short Python and SQLite requests. With both at depth 5, TP reached 36.63 versus 26.37 tokens/s for layers (1.39×). With all speculative decoding disabled, TP reached **1.08×** the two-PC layer baseline. The 1.6× target for TP alone remains open. [Matched comparison and CSV](TP.md#matched-dspark-comparison) · [Repeat the test](GUIDE.md#compare-dspark-on-and-off)

**Why try Linux next?** [AMD documents multi-node RCCL support for Strix Halo](https://rocm.blogs.amd.com/ecosystems-and-partners/rocm-7.13-blog/README.html). Native Linux gives us a way to test GPU collectives beyond the Windows host-managed exchanges in this build. All timings here are from Windows. [What would change on Linux](TP.md#why-test-linux-next)

The [TP + DSpark preset](GUIDE.md#deepseek-tensor-parallelism-with-dspark) decoded the same Python and SQL answers at **about 36 tokens/s** versus **27.46 tokens/s** for our earlier two-machine layer run. Both used all six routed experts. The draft depth and execution settings also changed.

**Repeat TP starts took 51.50 s and 45.91 s** with the [weight cache](GUIDE.md#cache-tp-weights-across-starts) enabled on both PCs. Coordinator outbound traffic fell from 81.50 GB in a 226.28 s baseline to 1.10 GB and 1.10 GB. This speeds up model loading. Allow extra time for the first build and at least 90 GB of additional free space per PC. [Cache measurements](TP.md#cached-tp-restarts) · [Launch data](tp-cache.csv)

[Comparison and timing breakdown](TP.md) · [Per-request data](tp-coding.csv) · [TP patch](tp-dspark.patch)

With [parallel allocation](RESULTS.md#overlapping-memory-allocation), the indexed build reached readiness in **43.00 s and 38.32 s** on two warm-cache starts. Use `-DirectIO -Pipeline -DraftOnly -Index -Prefetch -ParallelAlloc` on the [Index build](GUIDE.md#coordinator-index) to repeat the trial.

The [indexed coordinator](GUIDE.md#coordinator-index) skipped 71.16 GB of repeated reads on a warm restart. A first run populated the index in 74.57 s to ready. The next run took **41.94 s** with 122 hits and concurrent peer prefetch. [Test conditions](RESULTS.md#indexed-peer-prefetch)

**DeepSeek cached start on Windows** — The [coordinator pipeline](GUIDE.md#coordinator-pipeline) cut time to ready from **187 s to 73 s** with the same rebuilt DLL, 256K context and a populated RPC disk cache. The two enabled trials took 72.92 and 72.94 seconds. This change targets startup. After loading, generation rates were similar. [Matched comparison](RESULTS.md#coordinator-pipeline) · [Per-request CSV](pipeline-runs.csv) · [Earlier loader tests](RESULTS.md#faster-cached-starts)

**DSpark on vs off** — With depth 3 the same Python and SQL answers took **14.40 s combined**, down from 27.02 s with the drafter disabled. Both passed all fixtures. The nine-request mix took 73.74 s vs 103.30 s, with some variation in prose length.

**Earlier measurements** — [Python and SQL](RESULTS.md#coding) · [DeepSeek layer placement](RESULTS.md#deepseek-layer-sweep) · [24 requests](layer-runs.csv). Starting the layers on the peer and finishing on the coordinator brought DeepSeek quote decoding from 15.68 to **20.50 tokens/s**. The first quote still took 3.76 s including prompt processing.

On the Python task, single Qwen4 took 4.01 s and dual DeepSeek 8.61 s. Both passed all 100 inputs. On SQL, DeepSeek returned one correct statement in 6.63 s. Qwen4 took 10.75 s and corrected its own failed first query in the same reply. [See the fixture scores](coding/results.csv).

## Code editing

The DeepSeek pipeline preset now tries short prompt matches before DSpark. A [Python rename](coding/rename.txt) went from **29.04 to 31.20 tokens/s**, taking 7.48 s versus 7.90 s including input processing. Across ten requests the total time fell by just 0.6%. All ten answers matched between the two runs. [Measurements and limitations](RESULTS.md#prompt-lookup) · [Per-request data](coding/lookup.csv)

## Original TP experiment

On a fixed 162-token Qwen4 laptop-inspection answer, the TP patch took dual-machine TP from **3.89 to 20.02 tokens/s**. Both runs used the same working weight-loading settings. The **5.14×** ratio compares two TP runs. Single-machine Qwen4 was still faster in our quote test.

| Dual-machine configuration | Quote, tok/s | Checklist, tok/s | Coordinator traffic after loading¹ |
|---|---:|---:|---:|
| Qwen4, stock TP | 3.89 | 3.89 | 14.51 GB |
| + reduction graph reuse | 11.28 | 11.70 | 1.70 GB |
| + overlap remote and local work | **18.12** | **20.02** | **1.70 GB** |
| DeepSeek V4.1 Flash 1214, patched TP | 10.33 | 11.85 | 1.98 GB |
| + DSpark speculative decoding | **16.28** | **16.10** | 2.23 GB |

¹ USB4 adapter bytes sent during all three requests, including prompt processing. Decimal GB. See [limitations and timings](RESULTS.md).

## What changed

1. **Fix output first.** In this setup forcing `-lm mmap -lzm auto` produced blank or incoherent output. Using `-lm none -lzm on` allowed ordinary weights to load directly while keeping the large embedding table mapped on demand. This CLI workaround alone restored usable Qwen4 output on stock b12973.
2. **Reuse reduction graphs.** Give auxiliary reduction graphs a fresh UID when the parent graph is rebuilt. The RPC backend can reuse a graph on subsequent steps. This change also affects other meta backend configurations, which we have not tested.
3. **Overlap transfers and compute.** In the two-device fallback with ROCm first and RPC second, schedule the remote graph first, queue a remote read, collect the local partial, then exchange results. The graph cache and overlap changes are in [one small source patch](q4-tp-overlap.patch). No transport protocol changes.

## Which setup should I use?

| Model and workload | Recommended starting point | Measured quote decode | Prompt + decode |
|---|---|---:|---:|
| Qwen4-35B-A3B UD-Q4_K_XL | **Single 395** | **44.67 tok/s** | **1.48 s** |
| Same Qwen4, comparison | Two 395s, 50:50 layer split | 33.33 tok/s | 2.46 s |
| Same Qwen4, comparison | Two 395s, patched TP | 18.12 tok/s | 3.55 s |
| DeepSeek-V4.1-Flash-1214 UD-IQ2_XXS | **Two 395s, peer first 20:21 + direct I/O + DSpark 3** | **20.95 tok/s** | 1.90 s |
| Same DeepSeek, earlier sweep | Two 395s, peer first 20:21 + staging + DSpark | 20.50 tok/s | 3.76 s |
| Same DeepSeek, historical comparison | Two 395s, 55:45 layer split + DSpark | 15.71 tok/s | 2.85 s |
| Same DeepSeek, comparison | Two 395s, patched TP + DSpark | 16.28 tok/s | 3.17 s |

Same Chinese quote prompt, same quantization within each model, 256K configured. The direct I/O row followed the coding requests. The other rows had a shorter warmup, which can affect prompt time. Qwen4 generated 60, 64 and 43 tokens respectively. DeepSeek generated 26 tokens in each case. Its weights outside the lazy table alone occupy about 154 GiB. We have no single-128-GiB DeepSeek result for this configuration. Do not compare different models as a speedup.

## What to run

Use the [Windows guide](GUIDE.md) with **llama.cpp b12973**. Single-machine inference needs only the stock package. Build `-Variant PeerStream` for the peer and use `-StreamCache`. For the coordinator build `-Variant Pipeline` and use `-DirectIO -Pipeline`. The five temporary buffers can occupy up to 7.5 GiB on the coordinator. Omit `-Pipeline` for serial loading. The scripts do not install drivers, change firmware or download models.

> [!WARNING]
> Upstream [llama.cpp RPC](https://github.com/ggml-org/llama.cpp/blob/b12973/tools/rpc/README.md) is experimental and insecure. Use two trusted, isolated test systems on a dedicated link. Never expose RPC to the internet, shared LANs or sensitive workloads.

For low latency on a model that fits on one machine, benchmark local inference first. For frequent DeepSeek restarts, compare cached layer splitting with [cached TP](TP.md#cached-tp-restarts). The latter needs extra disk space on both PCs.

Independent experiment. No affiliation with AMD, ggml or the model authors. The patch is based on [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/b12973), distributed under the [MIT license](LICENSE). Model weights and vendor binaries are excluded.
