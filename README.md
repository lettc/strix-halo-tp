# Strix Halo TP

**Two Ryzen AI Max+ 395 PCs, one USB4 cable, Windows and ROCm.** An experimental llama.cpp patch for tensor-parallel (TP) inference across a local GPU and a remote RPC GPU.

[中文说明](README.zh-CN.md) · [Reproduction guide](GUIDE.md) · [Measurements](RESULTS.md) · [CSV](results.csv) · [Patch](q4-tp-overlap.patch)

On a fixed 162-token Qwen4 laptop-inspection answer, the patch took dual-machine TP from **3.89 to 20.02 tokens/s**. Both runs used the same working weight-loading settings. The **5.14×** ratio compares two TP runs. Single-machine Qwen4 was still faster in our quote test.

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

## What to run

Use the [Windows guide](GUIDE.md) with **llama.cpp b12973** on both computers. Build the patched `ggml-base.dll` for a separate coordinator directory. Keep the peer on stock b12973. The scripts do not install drivers, change firmware or download models.

> [!WARNING]
> Upstream [llama.cpp RPC](https://github.com/ggml-org/llama.cpp/blob/b12973/tools/rpc/README.md) is experimental and insecure. Use two trusted, isolated test systems on a dedicated link. Never expose RPC to the internet, shared LANs or sensitive workloads.

For low latency on a model that fits on one machine, benchmark local inference first. For frequent restarts, cached layer splitting merits a comparison. Our DeepSeek TP launch still transferred about 82 GB before the first request.

Independent experiment. No affiliation with AMD, ggml or the model authors. The patch is based on [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/b12973), distributed under the [MIT license](LICENSE). Model weights and vendor binaries are excluded.
