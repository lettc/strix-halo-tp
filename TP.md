# DeepSeek V4.1 Flash on two Windows 395s

[Build and run](GUIDE.md#deepseek-tensor-parallelism-with-dspark) · [Per-request data](tp-coding.csv) · [Code fixtures](coding/prompts.json)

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
