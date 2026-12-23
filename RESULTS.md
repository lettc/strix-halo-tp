# Measurements and caveats

[TP coding and benchmark data](TP.md) · [Overview](README.md) · [Test prompts](Benchmark.ps1)

## Overlapping memory allocation

The coordinator can start allocating the peer's weight buffer before allocating its local GPU buffer. The [allocation patch](rpc-alloc.patch) uses a future to own the result until the loader reaches the RPC context. Tested with `-DirectIO -Pipeline -DraftOnly -Index -Prefetch -ParallelAlloc` and the original streaming peer.

From the first weight-loading message to the local buffer size report, serial allocation took 12.30 s and parallel allocation took 7.36 s. Joining the peer worker took 0.04 ms. The first parallel launch reached readiness in 43.00 s. Both runs used a warm index and different builds, so startup times include build and launch variance. The [nine requests](allocation.csv) took 75.20 s after startup on the parallel build and matched the control after trimming whitespace. Startup and traffic totals repeat within each trial.

A second process restart with the same clean build reached health readiness in **38.32 s**. The allocation interval was 7.30 s, again with a 0.04 ms join. Both starts reported 122/122 index hits. Only arithmetic and quote checks ran on the repeat. Both passed. This is a warm-cache result measured from coordinator launch, with the peer already listening. It excludes SSH setup, OS boot and starting the RPC listener.

Use a clean build directory. The loader header changed, and reusing stale objects can cause a crash before readiness.

## Indexed peer prefetch

One restart pair with the same [indexed build](GUIDE.md#coordinator-index), warm peer cache, USB4 at MTU 9000, 20/21 peer-first split, 256K configured, DSpark depth 3 on the coordinator, no prompt lookup. Each launch restarted both services and polled health at 300 ms intervals. The OS stayed up.

| Coordinator | Ready (s) | Index hits | Local reads skipped (bytes) | Startup TX (bytes) |
|---|---:|---:|---:|---:|
| Build empty index | 74.57 | 0/122 | 0 | 512466351 |
| Reuse index and prefetch | 41.94 | 122/122 | 71161446400 | 512461635 |

The loader waited 1.10 ms at the join on the second start. The peer still read its local cache. This pair combines reuse and overlap, with one measurement per condition. It does not isolate either effect or measure a cold peer. A separate CPU stress workload started on the peer after readiness during the second request suite. Exclude that suite from sustained generation comparisons.

## Prompt lookup

We borrowed the idea of trying a context match before the draft model from [Gufo's decode description](https://github.com/gufo-org/gufo/blob/main/docs/internal/models/deepseek-v4.1-flash/ROCM.md#decode). We used llama.cpp b12973's built-in `ngram-map-k,draft-dspark` with a five-token key and at most three proposed tokens per match. DSpark stays on the coordinator at depth 3. Both trials used the same pipeline DLL, streaming peer, 20/21 split, original six routed experts, 256K configured, temperature zero and one direct USB4 link.

| Trial | Rename tokens | Rename tok/s | Rename time | Ten requests | Ready |
|---|---:|---:|---:|---:|---:|
| DSpark | 168 | 29.04 | 7.90 s | 79.90 s | 73.21 s |
| Short lookup + DSpark | 168 | 31.20 | 7.48 s | 79.40 s | 72.87 s |

The original nine prompts were followed by a [fixed code edit](coding/rename.txt). Each request had a fresh chat history. Both servers restarted between trials. All ten trimmed responses matched across runs, including the exact edited function. The reviewed Python and SQL answers passed 100 and 8 fixtures respectively. Request time sums prompt and generation milliseconds from the server, excluding startup. The edit accounted for about 0.42 s of the 0.50 s saved. With only one run per setup the aggregate difference may be noise. [Raw timings](coding/lookup.csv)

## Coordinator pipeline

The coordinator still reads the model files when the peer cache is warm. With b12973's synchronous weight setter, a single loader thread would read a tensor, compute its RPC cache key, wait for the peer response and only then read the next tensor. [This coordinator patch](rpc-pipeline.patch) keeps file reads on one thread and uses up to five buffers for independent RPC weight submissions. The existing dispatcher handles network messages. Neither the cache key computation nor the wire protocol changed.

We used the same two Windows 395 machines, USB4 at MTU 9000, 96 GiB graphics allocation per machine, 256K configured, DSpark depth 3 and 20/21 peer-first layers. The coordinator used direct I/O with lazy loading and the peer used the streaming cache reader. We restarted both server processes for each trial. No OS reboot. See the [per-request CSV](pipeline-runs.csv) and [build steps](GUIDE.md#coordinator-pipeline).

The first trial let the stock coordinator place DSpark automatically. It reported 2,671 MiB of draft weights on the local GPU and 4,931 MiB on the peer. This changed cache coverage. Its 5.71 GB of startup traffic and 208.35 s to ready are not controlled comparisons with the subsequent launches. During the nine requests the coordinator sent about 460 MB, compared with about 320 MB when the draft stayed local. The earlier stock run with a local draft in [startup-runs.csv](startup-runs.csv) took 73.74 s for the nine requests versus 76.27 s with automatic placement. This single comparison on b12973 does not establish an optimal placement for other setups.

| Trial | Coordinator | DSpark | Ready (s) | Startup TX (MB) | Nine requests (s) | Python tok/s | SQL tok/s |
|---|---|---|---:|---:|---:|---:|---:|
| 1 | Stock | Automatic | 208.35 | 5714.83 | 76.27 | 27.33 | 26.36 |
| 2 | Pipeline on | Local | 72.92 | 512.46 | 75.07 | 27.58 | 26.72 |
| 3 | Pipeline off | Local | 187.33 | 512.46 | 73.71 | 28.56 | 27.54 |
| 4 | Pipeline on | Local | 72.94 | 512.46 | 73.63 | 28.44 | 27.62 |

Trials 2–4 used the **same rebuilt llama.dll**, toggling only `STRIX_RPC_PIPELINE` between launches. Mean enabled startup was 72.93 seconds, down 61% from the disabled trial. The peer streamed 122 large cached tensors totaling 71.16 GB in each of these trials. No new cache writes were observed. The gain came with additional transient host memory. Available physical memory sampled on the coordinator during the large RPC reads was about 18 GiB enabled and 24 GiB disabled. These are snapshots, not peak measurements.

All four runs returned the same text for each corresponding request. The Python and SQLite answers matched the previously reviewed solutions and passed 100/100 and 8/8 fixtures. The nine-request totals sum prompt and generation time, excluding startup. Inference time varied slightly in both directions. The start timer covers coordinator process launch to a successful health poll, with the peer already listening. Polling granularity is about three seconds. Two enabled trials and one disabled trial support a setup-specific startup comparison. They do not establish run-to-run variability.

### Scope and tradeoffs

The pipeline applies only to eligible direct reads of contiguous, non-view RPC tensors of at least 32 MiB, with at most 1,536 MiB per aligned buffer. It skips mapped data, the native async upload path and tensor checking. Each worker retains its own data until the RPC setter returns. The loader waits for completion before reusing buffers and at the end of loading. The extra temporary memory is the cost of overlapping work. The Windows page file was system managed. We did not benchmark a cold peer cache, test cancellation under memory pressure, or send a full 256K prompt.

## Faster cached starts

We kept the DeepSeek checkpoint, 20/21 peer-first placement, 256K context and USB4 link unchanged. The peer's RPC disk cache already contained the weights for this placement. Each row started a new coordinator and peer process, with no reboot. The operating system's file cache may differ. The times exclude starting the peer. Readiness is polled every few seconds, so small differences are noise.

| Coordinator loader | Peer cache reader | Draft depth | Ready | Loading TX | Requests |
|---|---|---:|---:|---:|---|
| Staged mmap | Stock | 3 | 462.62 s | 512.47 MB | Earlier coding run |
| Staged mmap | Streaming | 3 | 387.47 s | 512.49 MB | Six office requests |
| Direct I/O | Streaming | 5 | 187.19 s | 512.47 MB | Coding then office |
| Direct I/O | Streaming | 3 | 187.19 s | 512.46 MB | Coding then office |

At depth 3, time to ready fell by about **275 seconds (60%)**. The first change was an optional peer-side DLL. Instead of reading a complete large cache file into a new vector, the peer overlaps four 8 MiB reads with synchronous GPU uploads. For the staged run it streamed 122 files totaling 71.16 GB. The per-file times summed to 25.69 seconds. This sum excludes time waiting for the coordinator. The next change used the stock coordinator's `-lm dio -lzm on` setting, which kept the large embedding table lazy and avoided staging mapped weight pages. All six office replies at depth 3 matched the original peer-first run exactly. The read mode also changes the order in which weights are loaded. We did not isolate compiler, cache state or run-order effects.

Loading TX barely changed. The main files still live on the coordinator, which still reads remote weights and computes the upstream cache keys. The peer also reads its cached weights locally. A cold peer or a new layer placement may transfer tens of GB more. See the [Windows instructions](GUIDE.md#optional-peer-cache-reader) and [per-request data](startup-runs.csv).

## Draft settings

The Q8_0 [DSpark file](https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF/blob/main/dspark/README.md) is the checkpoint's optional block drafter. This experiment compares loading that 7.98 GB file with omitting it. Every row used the same direct I/O coordinator, streaming peer, 20/21 layer split, temperature 0, 256K context and nine requests. Use the [reproduction guide](GUIDE.md#choose-a-preset) for the exact switches.

| Draft | Ready (s) | Python tok/s | SQL tok/s | Quote tok/s | Guide tok/s | Nine requests (s) |
|---|---:|---:|---:|---:|---:|---:|
| Off | 184.10 | 12.48 | 12.51 | 12.38 | 12.37 | 103.30 |
| **Depth 3** | 187.19 | 28.10 | **27.61** | **20.95** | **15.42** | **73.74** |
| Depth 5 | 187.19 | 28.97 | 22.74 | 18.12 | 11.02 | 101.24 |
| Depth 5, confidence threshold 0.5 | 187.20 | **29.59** | 23.81 | 20.40 | 13.42 | 80.67 |

Depth 3 had the shortest total time in this mix. For the two coding tasks, all four settings returned identical code (168 Python and 121 SQL tokens) and passed 100 Python and 8 SQLite fixtures. Prompt plus decode for these two requests fell from 27.02 s without a drafter to 14.40 s at depth 3. The same setting accepted 123/132 proposed tokens for Python and 87/99 for SQL. The deeper draft accepted 139/140 for Python but only 368/1700 for the guide. Adding the cutoff reduced guide proposals to 388 and accepted 268. The higher acceptance fraction alone did not produce the fastest response.

The nine timings sum server prompt and decode time including the math requests. They exclude startup. One run per setting, in the order shown in [startup-runs.csv](startup-runs.csv). The first CSV run covers only the six office prompts and uses the staged coordinator. The four direct I/O runs generated different guide lengths (689, 658, 709 and 640 tokens in table order). Combined times reflect both length and speed. The small ready-time gap between draft on and off is within one health-poll interval. No power-cycle or full 256K input test.

Per-request timings and truncation flags come from the server logs, rounded to their printed precision. `truncated=0` reports the server slot flag. The final no-draft run ended before its whole-run TX counter was collected, so that field is empty. The other TX fields and startup times are repeated within a run. The first five no-draft answers were checked directly. For the last four we recovered timing and slot status only.

## Test conditions

One pair of Ryzen AI Max+ 395 PCs, each with 128 GiB unified memory and Radeon 8060S, AMD Windows driver 32.0.23027.2005, 96 GiB graphics allocation. One USB4 cable, IPv4 MTU 9000, TCP. The coordinator used its local ROCm GPU and a single remote ROCm GPU through RPC. The machines swapped roles for the two models because of file placement.

Base revision [b12973, 59b716523](https://github.com/ggml-org/llama.cpp/tree/59b716523f1ba73be12a9f0f51eb4c072b7fa523). Earlier TP and staged-loader builds changed ggml-base on the coordinator. The new streaming reader changes ggml-rpc on the peer. TP used equal weights, one slot, 262,144 context, F16 K/V, Flash Attention on, 256 batch and 128 microbatch. Temperature 0, reasoning off. No draft model for Qwen4.

Each request had a fresh messages array. The three requests shared a server session and could reuse prompt cache. They asked for 37 + 58, a purchase total and remaining budget, then a five-item laptop acceptance checklist. The six-request run added a buying guide, the quote again and the arithmetic again. Output limits were 256 and 1,050 respectively. **We did not test a full 256K prompt.**

## Correctness before speed

With forced `-lm mmap -lzm auto`, Qwen4 TP returned whitespace across two hosts and incoherent text in a one-device meta-backend control. Layer splitting answered the arithmetic and quote correctly. A test with mmap retained and lazy mode disabled still produced incoherent text. With `-lm none -lzm off` the same stock TP build produced coherent output for Qwen4. With `-lm none -lzm on` it also kept the large embedding table mapped. This was the setting used for the patch comparison.

This isolates a loading-path workaround in our configuration. The underlying defect has not been traced to a particular kernel. We excluded degenerate output from all speed comparisons.

## Same prompts, same model, same loading mode

Qwen4-35B-A3B UD-Q4_K_XL. The checklist used 162 generated tokens and the quote 43 throughout. Each row is a single three-request run.

| Coordinator | Quote decode (tok/s) | Checklist decode (tok/s) | Checklist prompt + decode (s) | Loading (s) | TX after loading (GB) |
|---|---:|---:|---:|---:|---:|
| Stock | 3.89 | 3.89 | 42.48 | 145.04 | 14.51 |
| Reduction UID change only | 11.28 | 11.70 | 14.90 | 145.55 | 1.70 |
| UID + overlap | 18.12 | 20.02 | 9.15 | 145.08 | 1.70 |

The checklist decode ratio was 5.14×. TX fell by about 88%. The table isolates the two code changes. The intermediate build used only the assignment to `ret->uid` guarded by `needs_rebuild`. The complete patch also overlaps local computation with the RPC read and changes device launch order for this pair.

A repeat with six requests produced 20.04 tok/s on the checklist, 19.00 on a 794-token guide, and 18.23 / 18.31 on the two quotes. Both quotes returned 20,550 and 450, and both arithmetic answers were 95. The longer guide was sampled for coherence. This is a short smoke test, without a perplexity or full numerical parity evaluation.

## Single versus dual Qwen4

The quote used identical Chinese text after the same math warmup, without DSpark. All runs returned the correct total of 20,550 and balance of 450.

| Mode | Reply tokens | Decode tok/s | Prompt + decode | Ready |
|---|---:|---:|---:|---:|
| One GPU, stock | 60 | 44.67 | 1.48 s | 21.64 s |
| Two GPUs, stock layer 1:1 | 64 | 33.33 | 2.46 s | 69.90 s |
| Two GPUs, patched TP 1:1 | 43 | 18.12 | 3.55 s | 145.08 s |

The first two rows used `-lm mmap -lzm auto` and F16 KV with Flash Attention enabled. For the second row, the coordinator used `-dev ROCm0,RPC0 -sm layer -ts 1,1`. The remote disk cache was already populated. That run used an earlier third prompt, so its whole-run TX should not be compared to TP. The single GPU decoded this quote about 34% faster than layer splitting. Loading times are observations with different cache states, not controlled cold-start measurements.

## Larger model

DeepSeek-V4.1-Flash-1214 UD-IQ2_XXS. DSpark used the separate Q8_0 draft on the coordinator. All three quote outputs used 26 tokens and gave the same correct amounts.

| Configuration | Quote decode (tok/s) | Quote prompt + decode (s) | Ready (s) |
|---|---:|---:|---:|
| Layer 55/45, cached, DSpark | 15.71 | 2.85 | 554.71 |
| Patched TP, no draft | 10.33 | 4.10 | 717.07 |
| Patched TP, DSpark | 16.28 | 3.17 | 711.01 |

DSpark accepted 16/27 proposed tokens for the quote and 83/204 for the checklist. The generation gain between the TP rows includes speculative decoding. We do not have a working unpatched DeepSeek TP control under the corrected loading settings, so we cannot assign a DeepSeek speedup to the patch alone. Layer splitting was quicker end-to-end on the quote. TP still sent about 81.6 GB at startup.

## DeepSeek layer sweep

The [four runs](layer-runs.csv) used the same six prompts in order, a fresh server each time, `-sm layer -lm mmap -lzm auto -fa auto`, 256K configured and a Q8_0 DSpark draft pinned to the coordinator. Depth is the maximum number of draft tokens. All four speed columns are decode tokens per second.

| Run | First device / split | Staging | Depth | Ready (s) | Quote | Checklist | Guide | Repeat quote |
|---|---|---|---:|---:|---:|---:|---:|---:|
| 1 | Coordinator 55/45 | Off, stock | 3 | 566.94 | 15.68 | 13.62 | 11.61 | 16.36 |
| 2 | Coordinator 55/45 | On | 3 | 478.75 | 15.81 | 13.73 | 11.76 | 2.90 |
| 3 | Coordinator 55/45 | On | 2 | 456.85 | 17.54 | 13.15 | 11.53 | 9.00 |
| 4 | Peer 20/21 | On | 3 | 496.09 | **20.50** | **17.47** | **15.31** | **21.04** |

**First choice for generation** — Run 4 puts the first layers on the peer and keeps the final layers and draft together on the coordinator. Relative to run 1, the same 26-token quote decoded 31% faster. Prompt processing rose from 2.23 to 2.54 seconds, so the first request improved only from 3.83 to 3.76 seconds. Across the six requests, coordinator USB4 TX after startup fell from 1.76 GB to 0.23 GB. The guide decoded 32% faster but also shrank from 763 to 658 tokens. Its 67.31 to 43.61 second change reflects both effects. The repeated quote can benefit from prompt caching.

**Startup** — The [optional Windows patch](layer-stage.patch) stages complete 32 MiB to 2 GiB mapped weight tensors for ROCm or RPC. Eight stripes copy into a temporary buffer before one synchronous upload, preserving whole-tensor RPC cache keys. This can require up to 2 GiB of extra commit per concurrent call. The very large lazy table is excluded. Runs 1 and 2 transferred about 808 MB apiece during launch and returned identical text on all six prompts. Run 2 reached ready 88 seconds sooner. The compiler and file cache can also affect startup. Changing placement in run 4 caused 72.60 GB of startup TX, so its readiness time is a different cache case.

**Limits** — All 24 requests ended normally. All arithmetic and quote answers were correct, and each checklist included the five requested topics. We did not score prose quality. The repeat quote took 9.96 seconds in run 2. The cause of this slowdown is unknown. These are individual runs, with changes to both device order and ratio, so they cannot isolate the effect of each change or predict sustained performance.

## Coding

[Exact prompts](coding/prompts.json) · [Fixtures](coding/verify.py) · [Per-request numbers](coding/results.csv) · [How to reproduce](GUIDE.md#coding-checks)

We restarted each server, warmed up with the arithmetic question, then sent one Python request and one SQLite request, each with a fresh messages array. Temperature 0, 768-token cap, same quantizations as above. Both servers answered 95 and all requests stopped normally. Times below are prompt plus generation on the server. They exclude model startup, manual review and fixture execution.

| Model | Task | Tokens | Decode tok/s | Time | Plain code only | First / final code passed |
|---|---|---:|---:|---:|---|---|
| Qwen4 single | Python | 165 | 44.79 | 4.01 s | Yes | 100/100 both |
| DeepSeek layer run 4 preset | Python | 168 | 26.89 | 8.61 s | Yes | 100/100 both |
| Qwen4 single | SQLite | 459 | 44.13 | 10.75 s | No | 0/8 then 8/8 |
| DeepSeek layer run 4 preset | SQLite | 121 | 26.12 | 6.63 s | Yes | 8/8 both |

The Python task selected the best eligible supplier per SKU. The 100 inputs include boundary cases, tie-breaking, input preservation and 92 seeded examples. For SQLite we varied payment state and shipment count, with equal-value line items, an unpaid order, an unshipped paid order and a vendor with no orders.

Qwen4 wrote two fenced SQL queries and an explanation in a single reply. Its first query included unshipped orders and could multiply amounts on repeated shipments. Its second query checked shipment existence and passed all eight fixtures. We extracted and tested each block separately without editing the SQL. Only the second was usable. DeepSeek returned just one query, deduplicating eligible orders before summing lines. It finished sooner on SQL despite its lower token rate. No retries or follow-up prompts. These are two tasks with many inputs, so the scores do not estimate general coding accuracy.

DSpark accepted 123/132 draft tokens for Python and 87/99 for SQL. For comparison the first quote and guide in run 4 accepted 16/27 and 333/972. Acceptance varies with the generated text. We did not run a matching no-draft coding control.

Qwen4 reached ready in 24.94 s. Reusing the same DeepSeek placement after run 4 cut loading TX from 72.60 GB to 0.51 GB. The coordinator still needed 462.62 s to reach ready, down from 496.09 s. This one repeat shows why a large reduction in traffic does not guarantee a similarly large reduction in waiting time.

## Reading the CSV

- `decode_tok_s` comes from llama.cpp's `predicted_per_second`. It excludes prompt processing. Short two-token answers are unreliable speed indicators.
- `request_seconds` uses the server's prompt and decode timings. `ready_seconds` measures coordinator process launch to the first successful health poll at roughly three-second intervals.
- `load_tx_bytes` and `run_tx_bytes` are coordinator adapter TX counter deltas from before launch to readiness and to the end of the run. They can include incidental traffic. The difference includes requests and prompt processing. These run totals are repeated for rows from the same run and must not be summed. The historical DeepSeek layer row in `results.csv` includes a separate follow-up and has no load-only measurement.
- The CSV contains selected measurements transcribed from the test runs. No private logs or machine identifiers are included. Results for other topologies, releases, quantizations and models are unknown.
