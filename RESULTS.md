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

**Other modes.** Earlier Qwen4 quote tests measured 44.67 tok/s on one device and 33.33 tok/s with two-way layer splitting. Those responses differed in length and the loading settings differed. The patched TP result remains below both.

## Larger model

DeepSeek-V4.1-Flash-1214 UD-IQ2_XXS. DSpark used the separate Q8_0 draft on the coordinator. All three quote outputs used 26 tokens and gave the same correct amounts.

| Configuration | Quote decode (tok/s) | Quote prompt + decode (s) | Ready (s) |
|---|---:|---:|---:|
| Layer 55/45, cached, DSpark | 15.71 | 2.85 | 554.71 |
| Patched TP, no draft | 10.33 | 4.10 | 717.07 |
| Patched TP, DSpark | 16.28 | 3.17 | 711.01 |

DSpark accepted 16/27 proposed tokens for the quote and 83/204 for the checklist. The generation gain between the TP rows includes speculative decoding. We do not have a working unpatched DeepSeek TP control under the corrected loading settings, so we cannot assign a DeepSeek speedup to the patch alone. Layer splitting was quicker end-to-end on the quote. TP still sent about 81.6 GB at startup.

## Reading the CSV

- `decode_tok_s` comes from llama.cpp's `predicted_per_second`. It excludes prompt processing. Short two-token answers are unreliable speed indicators.
- `request_seconds` uses the server's prompt and decode timings. `ready_seconds` measures coordinator process launch to the first successful health poll at roughly three-second intervals.
- `load_tx_bytes` and `run_tx_bytes` are coordinator adapter TX counter deltas from before launch to readiness and to the end of the run. They can include incidental traffic. The difference includes requests and prompt processing. These run totals are repeated for rows from the same run and must not be summed. The layer row includes a separate follow-up and has no load-only measurement.
- The CSV contains selected measurements transcribed from the test runs. No private logs or machine identifiers are included. Results for other topologies, releases, quantizations and models are unknown.
