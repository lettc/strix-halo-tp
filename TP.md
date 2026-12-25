# DeepSeek V4.1 Flash on two Windows 395s

[Build and run](GUIDE.md#deepseek-tensor-parallelism-with-dspark) · [Per-request data](tp-coding.csv) · [Code fixtures](coding/prompts.json)

## Matched DSpark comparison

**Adding DSpark to the same TP setup raised throughput from 13.54 to 36.63 tokens/s (2.71×).** The two-PC speedup from switching from layer splitting to TP with drafting disabled was 1.08×. The 1.6× goal for that comparison would require 20.05 tokens/s. The [b12973 DeepSeek V4.1 implementation](https://github.com/ggml-org/llama.cpp/blob/b12973/src/models/deepseek41.cpp#L223-L225) uses a separate DSpark file and has no native MTP graph.

| Split | Speculative mode | Python tok/s | SQLite tok/s | Combined tok/s | Decode time (s) | Ready (s) |
|---|---|---:|---:|---:|---:|---:|
| Layers 20/21 | None | 12.52 | 12.54 | 12.53 | 68.72 | 30.12 |
| Layers 20/21 | DSpark Q8_0, depth 3 | 28.17 | 27.19 | 27.75 | 31.02 | 32.29 |
| Layers 20/21 | DSpark Q8_0, depth 5 | 29.03 | 23.38 | 26.37 | 32.66 | 32.23 |
| TP 1:1 | None | 13.58 | 13.47 | 13.54 | 63.60 | 33.28 |
| TP 1:1 | DSpark Q8_0, depth 5 | 39.55 | 33.22 | 36.63 | 23.51 | 37.70 |

[All 30 timed requests](tp-draft-comparison.csv) · [Run the comparison](GUIDE.md#compare-dspark-on-and-off)

**Layers gained 2.22× at depth 3 and 2.10× at depth 5** relative to the same indexed layer preset with speculation disabled. Depth 5 helped Python slightly but slowed SQLite. The layer runs accepted 630/693 proposals at depth 3 (90.9%) and 697/820 at depth 5 (85.0%). Including prompt processing, the three layer configurations took 73.28, 36.29 and 37.64 seconds respectively. Both draft runs used DSpark alone, with n-gram lookup disabled.

With DSpark depth 5 on both sides, TP was 38.9% faster than layers. Comparing TP depth 5 against the faster depth-3 layer run gives a 32.0% gain. The latter comparison changes both the split and draft depth. TP depth 3 was not part of this series.

Each row covers three alternating Python/SQLite pairs after one arithmetic warm-up. Each pair produced 168 and 121 tokens, respectively. The first token of each answer belongs to prompt processing. Combined throughput is 861 divided by cumulative decode seconds. All 30 responses stopped normally and matched the reviewed answers after trimming and CRLF normalization. TP with DSpark accepted 699 of 810 candidates (86.3%), including 414/435 for Python and 285/375 for SQLite. Including prompt processing, the two TP configurations took 68.48 and 28.37 seconds over six requests. Repeated prompts can reuse the prompt cache.

Both TP runs used the same release libraries, expert split, F16 KV, disabled HIP graph replay, 360/360 weight-cache hits and a single USB4 TCP link at MTU 9000. Both processes restarted between configurations. The earlier same-day layer reference used the same hardware and workload with the indexed 20/21 preset. Each machine had 96 GiB reserved for graphics and 32 GiB for the OS. All runs used six routed experts, a 262144-token limit, one sequence, temperature zero and reasoning off. The three pairs share one server launch per configuration. These short code prompts cannot predict acceptance on long inputs, chat or other code.

## Why test Linux next

[AMD's ROCm 7.13 notes](https://rocm.blogs.amd.com/ecosystems-and-partners/rocm-7.13-blog/README.html) describe multi-node Strix Halo support from 7.12 and optimizations for Ethernet clusters in 7.13. Our Windows HIP build lacks the cross-process rank initialization entry point. Running native Linux with RCCL would let us measure how much of the host-side scheduling and synchronization can be avoided. The Windows tests used USB4 IP networking. We have no Linux speedup measurement for this pair.

For a controlled follow-up, build b12973 with `GGML_HIP_RCCL=ON`, HIP and RPC enabled. Use two separate RPC endpoints, one per GPU, on an isolated test network. The [RPC communicator](https://github.com/ggml-org/llama.cpp/blob/b12973/ggml/src/ggml-rpc/ggml-rpc.cpp) expects both ranks to be RPC devices. Verify backend communicator selection on both servers and RCCL transport logs. Compare against pairwise communication on the same Linux setup, then repeat the layer baseline and the two TP rows. Changing only the OS would leave the current mixed local/RPC topology untested for RCCL.

## Earlier builds

**The original clean TP build decoded the two code answers at 35.84 tokens/s.** The earlier layer configuration reached 27.46 tokens/s on identical output. That is a 30.5% increase in decode throughput. Including prompt processing, the two requests took 12.55 s versus 14.56 s. For repeat starts, see [cached TP restarts](#cached-tp-restarts) and the [indexed layer configuration](RESULTS.md#indexed-peer-prefetch).

| Configuration | Python tokens/s | SQL tokens/s | Combined tokens/s | Ready (s) |
|---|---:|---:|---:|---:|
| Two PCs, layers 20/21, DSpark depth 3 | 28.04 | 26.69 | 27.46 | 71.83 |
| TP, 4+2 groups, depth 5, two starts | 37.40–37.45 | 32.59–32.92 | 35.25–35.39 | 196.74–197.01 |
| TP with shared expert adjustment, three starts | 38.70–39.24 | 32.79–33.03 | 35.99–36.31 | 191.16–197.77 |
| Clean build of the published TP patches | 38.51 | 32.69 | 35.84 | 226.28 |

The release row used the rebuilt coordinator and peer libraries on the same pair, with a separate test harness and the same prompts and decoding settings. The earlier balanced runs used development builds. Timing probes were removed from the published patch. The layer baseline used a different draft depth, loading strategy and execution settings, so the comparison measures complete configurations. There is no single-machine result for this checkpoint. The experiments used short code prompts with one sequence and a 262,144-token context limit.

## Cached TP restarts

| Build and store state | Hits | Ready (s) | Coordinator sent (GB) | Code tokens/s |
|---|---:|---:|---:|---:|
| [Previous TP release](https://github.com/lettc/strix-halo-tp/tree/781171d667c3e486e550e6d0baf1f898d8e4ea94), store off | — | 226.28 | 81.50 | 35.84 |
| Clean rebuild, prepared store A | 360/360 | 51.50 | 1.10 | 35.70 |
| Clean rebuild, prepared store B | 360/360 | 45.91 | 1.10 | 36.27 |

Both reloads used the same prepared files. Both returned the same reviewed Python and SQL answers as the baseline. The benchmark harness restarted both processes between trials without rebooting Windows. The peer was already listening at the beginning of each timed interval. The baseline is the previous release measurement, taken separately. Two samples show the startup benefit but do not establish a decode speedup.

**Preparation cost.** The development build spent 419.46 s preparing the first 240 entries. Expanding coverage from 240 to 360 took another launch of 53.11 s. The rebuilt release reused those compatible files. A full 360-entry build starting with empty caches was not timed. See [all eight launches](tp-cache.csv) for the preparation sequence, outbound bytes and individual decode times.

[`-PairTP -TPStore`](GUIDE.md#cache-tp-weights-across-starts) keeps one contiguous weight partition on each PC. On a hit, the coordinator reads its own partition while the peer looks up and loads the other from its RPC disk cache. Across 360 hits the loader skipped 162.83 GB of source reads. The two partitions accounted for 81.43 GB and 81.40 GB. Other weights still follow the regular path. Keep the original model.

This is an opt-in loading change. The draft depth, routing, context and RPC protocol stay the same. The [coordinator patch](tp-store.patch) accepts simple contiguous two-way ROCm/RPC weight splits on the direct I/O path. The [manifest](tp-cache.h) binds file identities, NTFS change records, source offset, tensor type and split geometry to the peer key. Missing or incompatible entries fall back to reading the source. The [peer patch](tp-store-peer.patch) requires a complete partition at offset zero. A metadata digest and size checks cannot detect arbitrary changes to the peer payload. Use only private caches on trusted systems.

## How the preset works

- The coordinator uses one local ROCm GPU and one remote ROCm GPU in a 1:1 tensor split. It can start the peer's next graph while the current result is in flight. A separate receiver handles one outstanding TCP read at a time. Small frames use scatter/gather sends on Windows. Ordered barriers still wait for the outstanding reply.
- The [TP patch](tp-dspark.patch) groups eligible quantized expert matrix operations over six verification positions into groups of four and two. The six positions consist of the anchor and five draft candidates. Each token still uses six routed experts. The target model verifies candidates.
- On the tested 2,304-wide shared expert, the device with the smaller block-aligned routed share gets 1,536 shared columns and the other gets 768. The split is gated on the model architecture, two devices, width and compatible block sizes. Floating-point order can change, so other answers may differ.
- The TP coordinator uses direct reads and lazy loading of the large table. HIP graph replay is disabled. DSpark runs on the local GPU. The loader index and the separate layer startup flags are disabled for this preset.

The two unbalanced reference runs used the same TP settings with `STRIX_TP_BALANCE` unset. To reproduce that comparison, omit the balance assignment from a local copy of the launcher and start with the variable absent. Both the default experiment and this control keep six routed experts.

## Measurement

Two Ryzen AI Max+ 395 PCs with 128 GiB each, 96 GiB graphics allocation, Windows ROCm, one dedicated USB4 TCP link at IPv4 MTU 9000. llama.cpp b12973, DeepSeek V4.1 Flash 1214 UD-IQ2_XXS, matching Q8_0 DSpark, temperature 0, reasoning off. We warmed up with arithmetic, then sent the Python and SQL prompts in separate requests. Each returned 168 and 121 tokens respectively. After trimming whitespace and normalizing line endings, every row matched the reviewed answers that passed 100 Python and eight SQLite cases. See [verification steps](GUIDE.md#coding-checks). This small sample does not establish accuracy on other tasks.

For each launch, divide 287 decoded tokens by the sum of the two decode times in seconds. Each first token counts toward prompt time. For the original release row this gives 287 / 8.006819. Readiness covers coordinator process launch through the first successful health check, with the peer already listening. Readiness and outbound byte counts repeat in both rows of a trial in `tp-coding.csv`. TP without the store sent about 81.5 GB during loading, versus 0.51 GB in the cached layer baseline. The public scripts leave interface MTU settings unchanged.

Use an isolated link and disposable copies of the b12973 distribution. The [build script](Build-Q4TP.ps1) checks the source digest, layers the patches in order, and prints the exact libraries to copy. The preset is opt-in. Existing layer and original TP commands remain available.
