# Measurements and caveats

[Overview](README.md) · [Raw numeric summary](results.csv) · [Test prompts](Benchmark.ps1)

## Test conditions

One pair of Ryzen AI Max+ 395 PCs, each with 128 GiB unified memory and Radeon 8060S, AMD Windows driver 32.0.23027.2005, 96 GiB graphics allocation. One USB4 link negotiated at 20 Gbit/s, IPv4 MTU 9000, TCP. The coordinator used its local ROCm GPU and a single remote ROCm GPU through RPC. The machines swapped roles for the two models because of file placement.

Base revision [b12973, 59b716523](https://github.com/ggml-org/llama.cpp/tree/59b716523f1ba73be12a9f0f51eb4c072b7fa523). Patched builds changed ggml-base on the coordinator only. TP used equal weights, one slot, 262,144 context, F16 K/V, Flash Attention on, 256 batch and 128 microbatch. Temperature 0, reasoning off. No draft model for Qwen4.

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
