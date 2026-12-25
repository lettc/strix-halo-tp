# Strix Halo 实测，单机、双机分层与张量并行

[English](README.md) · [部署步骤](GUIDE.md) · [测试细节](RESULTS.md) · [实测数据](results.csv) · [源码补丁](q4-tp-overlap.patch)

两台 Ryzen AI Max+ 395，各 128 GiB 统一内存，Windows 原生 ROCm，单根 USB4 直连。推理使用 llama.cpp b12973，配置上下文 262,144 token。

**Qwen4 推荐单机。DeepSeek 长时间运行可试双机 TP，频繁重启可用带索引的分层模式。**

## DeepSeek 双机最终对照

两台机器各分配 96 GiB 显存和 32 GiB 系统内存。本版 DeepSeek V4.1 Flash 使用独立的 DSpark 草稿模型。

| 解码方式 | 分层 20/21 | 张量并行 1:1 |
|---|---:|---:|
| 关闭投机解码 | 12.53 token/s | 13.54 token/s |
| DSpark 三步 | **27.75 token/s** | 本轮未测 |
| DSpark 五步 | 26.37 token/s | **36.63 token/s** |

分层三步的速度为关闭时的 **2.22 倍**，五步的 Python 略快，但 SQLite 较慢。张量并行五步为关闭时的 **2.71 倍**。两边都开五步时，张量并行比分层快 38.9%。对比本轮较快的分层三步，张量并行五步快 32.0%。关闭投机解码时，张量并行提速 8.0%，仍未达到 1.6 倍目标。

每项配置各测三组 Python 和 SQLite 短代码题，30 份答案全部核对通过。分层开启三步草稿后，六次请求的累计解码时间从 68.72 秒降至 31.02 秒。张量并行开启五步草稿后，从 63.60 秒降至 23.51 秒。其他任务的收益取决于草稿命中率。[测试明细](TP.md#matched-dspark-comparison) · [每题数据](tp-draft-comparison.csv) · [复测命令](GUIDE.md#compare-dspark-on-and-off)

**建议下一轮在原生 Linux 上验证 RCCL。** [AMD 已为 Strix Halo 多机通信提供优化](https://rocm.blogs.amd.com/ecosystems-and-partners/rocm-7.13-blog/README.html)。本次 Windows 构建由主机调度两端的数据交换。Linux 可以进一步验证把跨机求和交给 GPU 通信库能节省多少等待。本项目还没有在 Linux 上测出可比成绩，USB4 直连的收益也需实测。

## 双机 TP 自动缓存

用同一套 TPHost 和 TPPeer 库，**不带草稿模型也能建立缓存**。主副机各加 `-TPStore`，主机用 `-Model` 选择 GGUF 或第一片分卷。首次加载自动准备分片，换模型后再切回来会检查并复用已有缓存。DeepSeek 配 DSpark 沿用下方的启动方式。

支持范围取决于 b12973 能否用双机 TP 加载该架构，以及权重能否按支持的方式切分。请保留原模型和两端缓存目录。首次准备可能更慢。缓存只加速加载。

[无草稿启动命令](GUIDE.md#tp-cache-without-a-draft-model) · [占用查询与清理](GUIDE.md#inspect-and-prune-the-tp-store)

| 模型 | 关闭缓存（秒） | 首次准备（秒） | 换回后（秒） | 原发送量（GB） | 换回发送量（GB） | 命中 |
|---|---:|---:|---:|---:|---:|---:|
| Qwen3.6-27B | 22.20 | 26.86 | 13.68 | 4.43 | 2.27 | 257/257 |
| Qwen4-35B-A3B | 23.40 | 99.67 | 9.03 | 12.12 | 1.22 | 161/161 |

[六次启动记录](tp-models.csv)中，两款模型共用缓存目录，每次都重启两端进程。每款模型的算术、报价答案均与各自基线一致。每种条件各测一次，计时从副机开始监听后主机启动算起，到服务就绪为止。实际收益受磁盘和原有 RPC 缓存影响。

运行 `./Manage-TPStore.ps1 -OlderThanDays 30` 可查看主机缓存总量和超过 30 天未写入的容量。加 `-Role Peer` 可查看副机。使用过自定义目录时带上原来的 `-StorePath`。按最后写入时间筛选，近期读取过的老分片也可能被选中。清理前停掉两端服务，加 `-Prune -WhatIf` 预览，再去掉 `-WhatIf` 确认。副机共享 RPC 缓存只读，只有单独初始化的专用目录支持清理。

## DeepSeek 双机 TP 和 DSpark

DeepSeek V4.1 Flash 1214 在同一组 Python 和 SQL 题上，双机 TP 加五步 DSpark 约 **36 token/s**，早期双机分层加三步 DSpark 为 **27.46 token/s**。两组都保留 6 个路由专家，答案一致。草稿深度和执行设置也有变化。

**双机 TP 重复启动**　原版从主机进程启动到服务就绪用了 226.28 秒，发送 81.50 GB。开启[权重缓存](GUIDE.md#cache-tp-weights-across-starts)后，重新编译的版本在已有缓存上两次用时 **51.50 秒、45.91 秒**，分别发送 1.10 GB、1.10 GB。两轮均命中 360 个分片，代码答案与基准一致。计时从副机已监听后开始，未重启系统。这里节省的是加载时间。

两端需更新对应的 TP 库，并在 `-PairTP` 后加 `-TPStore`。建议每台预留至少 90 GB 额外盘空间。首次准备会更慢，开发版建前 240 个分片用了 419.46 秒。发布版复用了已扩充到 360 个分片的缓存，未单独测从空目录建满的时间。[逐次实测数据](tp-cache.csv) · [缓存机制与限制](TP.md#cached-tp-restarts)

[双机 TP 构建和启动](GUIDE.md#deepseek-tensor-parallelism-with-dspark) · [详细对比](TP.md) · [逐题计时](tp-coding.csv) · [TP 补丁](tp-dspark.patch)

采用分层时，副机先算前半段，主机负责后半段和 DSpark 草稿模型。DeepSeek 同一道报价题的生成速度从 15.68 提到 20.50 token/s，算上输入处理，首次回答用时从 3.83 降至 3.76 秒。详见[分层测试](RESULTS.md#deepseek-layer-sweep)、[逐题数据](layer-runs.csv)和[代码测试](RESULTS.md#coding)。

## 代码编辑实测

双机分层启动命令沿用下方配置。主机先匹配上下文里连续 5 个 token，命中后最多复用接下来的 3 个 token 作为候选，未命中交给 DSpark。候选由主模型验证。保留 6 个路由专家。

在[变量改名题](coding/rename.txt)上，生成速度从 **29.04 提到 31.20 token/s**，包含输入处理的用时从 7.90 秒降到 7.48 秒。十次请求的回答逐题一致，总耗时从 79.90 秒降到 79.40 秒，缩短约 **0.6%**。每种配置只跑一轮，不能据此认定所有任务都会提速。[逐题数据](coding/lookup.csv) · [测试条件](RESULTS.md#prompt-lookup)

## 新版双机启动

在索引和预取基础上，增加 `-ParallelAlloc` 后两台机器同时分配模型内存。新版首次启动 **43.00 秒**，第二次 **38.32 秒**，分配阶段两次都节省约 5 秒。副机已就绪，计时从启动主机进程到健康检查通过。第一轮九题答案与对照一致，第二轮仅验证算术和报价。[并行分配实测](RESULTS.md#overlapping-memory-allocation)

主机建立本地索引后，重启时命中 **122/122** 个大权重，跳过约 71.16 GB 的主机重复读取，同时让副机从自己的缓存加载。首建索引用了 74.57 秒，第二次启动并行预取用了 **41.94 秒**。这组测试重启了两个进程，未重启 Windows。使用独立测试目录，主机需要同时更换两份 DLL。详见[构建和回退](GUIDE.md#coordinator-index)与[测试条件](RESULTS.md#indexed-peer-prefetch)。

副机缓存命中时，同一份主机 DLL 关闭并行需要 **187.33 秒**，开启后两次分别为 **72.92 秒和 72.94 秒**，等待时间缩短约 61%。计时从主机进程启动到健康检查通过，副机 RPC 服务已就绪。首次加载、换分层位置或重启电脑后可能更慢。生成速度变化很小。

| 主机读取方式 | 副机缓存 | 启动到就绪 | 主机发出 |
|---|---|---:|---:|
| 原来的分块加载 | 原版 | 462.62 秒 | 512.47 MB |
| 原来的分块加载 | 并行分块读取 | 387.47 秒 | 512.49 MB |
| 原版直接读盘 | 并行分块读取 | 187.19 秒 | 512.46 MB |
| 新版直接读盘，关闭并行 | 并行分块读取 | 187.33 秒 | 512.46 MB |
| 新版直接读盘，开启并行 | 并行分块读取 | **约 73 秒** | 512.46 MB |
| 本地索引命中并行预取 | 并行分块读取 | **41.94 秒** | 512.46 MB |

副机使用 `-Variant PeerStream` 构建的 `ggml-rpc.dll`，启动加 `-StreamCache`。主机使用 `-Variant Pipeline` 构建的 `llama.dll`，启动加 `-DirectIO -Pipeline`。主机从文件顺序读取权重，最多让五个工作线程同时计算不同权重的原有缓存键。副机已有的缓存可以继续使用。只在主机有充足内存时使用，五个临时缓冲区合计最多占 7.5 GiB。去掉 `-Pipeline` 就能用同一份 DLL 恢复串行加载。[并行实验](RESULTS.md#coordinator-pipeline) · [逐题记录](pipeline-runs.csv) · [早期测试](RESULTS.md#faster-cached-starts)

## DSpark 到底快多少

这套 GGUF 把原模型的草稿模块单独存为约 7.98 GB 的 [DSpark Q8_0 文件](https://huggingface.co/unsloth/DeepSeek-V4.1-Flash-1214-GGUF/blob/main/dspark/README.md)。主模型可以独立运行。下面四轮都用主机直接读盘和副机分块读取，每轮各跑九次请求。

| 草稿设置 | Python token/s | SQL token/s | 长文 token/s | 九次合计 |
|---|---:|---:|---:|---:|
| 关闭 | 12.48 | 12.51 | 12.37 | 103.30 秒 |
| **深度 3** | 28.10 | **27.61** | **15.42** | **73.74 秒** |
| 深度 5 | 28.97 | 22.74 | 11.02 | 101.24 秒 |
| 深度 5，置信度阈值 0.5 | **29.59** | 23.81 | 13.42 | 80.67 秒 |

混合使用推荐深度 3。四轮两道代码题的答案逐字相同，均通过 Python 100/100 和 SQL 8/8。两道代码题含输入处理的合计时间从 27.02 秒减至 14.40 秒。九次合计不含模型启动，长文长度有差异。每档各测一轮。[测试细节和限制](RESULTS.md#draft-settings)

## 早期代码实测

| 模型 | Python 选供应商 | SQL 修复重复计费 |
|---|---|---|
| 单机 Qwen4 | 4.01 秒，100/100 | 10.75 秒，首条 0/8，末条 8/8 |
| 双机分层 DeepSeek | 8.61 秒，100/100 | 6.63 秒，8/8 |

每题只问一次。Qwen4 在同一次回复中先写错 SQL，再自行修正，还附带解释。DeepSeek 两题都直接返回代码，生成速度分别为 26.89 和 26.12 token/s。时间包含输入处理和生成，不含启动和验收。通过数对应两道题的测试用例，不能推算整体编程准确率。[逐题结果](coding/results.csv)可供复核。

## 早期双机 TP 对照

**Qwen4 在同一份 162 token 的验收清单上，从 3.89 提升到 20.02 token/s。** 这里比较的是双机 TP 优化前后。报价题里，同一模型单机约 44.67 token/s，双机分层约 33.33 token/s，仍然快于双机 TP。

| 双机测试 | 报价题 token/s | 验收清单 token/s |
|---|---:|---:|
| Qwen4 原版 TP，已解决乱码 | 3.89 | 3.89 |
| 复用归并计算图 | 11.28 | 11.70 |
| 再让远端传输与本地计算重叠 | 18.12 | 20.02 |
| DeepSeek V4.1 Flash 1214 优化 TP | 10.33 | 11.85 |
| 再开启 DSpark 草稿预测 | 16.28 | 16.10 |

## 日常使用建议

| 模型 | 运行方式 | 报价题生成速度 | 处理输入和生成合计 |
|---|---|---:|---:|
| Qwen4-35B-A3B | **单机** | **44.67 token/s** | **1.48 秒** |
| 同一 Qwen4 | 双机分层 50:50 | 33.33 token/s | 2.46 秒 |
| 同一 Qwen4 | 双机优化 TP | 18.12 token/s | 3.55 秒 |
| DeepSeek V4.1 Flash 1214 | **副机优先分层 20:21 + 直接读盘 + DSpark 深度 3** | **20.95 token/s** | 1.90 秒 |
| 同一 DeepSeek，早期对照 | 副机优先分层 20:21 + 分块加载 + DSpark | 20.50 token/s | 3.76 秒 |
| 同一 DeepSeek，早期对照 | 主机优先分层 55:45 + DSpark | 15.71 token/s | 2.85 秒 |
| 同一 DeepSeek | 双机优化 TP + DSpark | 16.28 token/s | 3.17 秒 |

同一报价问题，配置上下文均为 256K。直接读盘这一轮先跑过代码题，预热程度会影响耗时。Qwen4 三次输出分别为 60、64、43 token，DeepSeek 每次均为 26 token。DeepSeek 除按需映射的大表外仅模型权重就约 154 GiB，本次没有同配置的 128 GiB 单机成绩。不同模型之间不能计算双机加速比。

单机 Qwen4 只需原版 b12973 和本地权重，使用 `-Role Single`。DeepSeek 先启动副机，再在主机使用 `-Role Coordinator -Mode Layer -Placement PeerFirst -Draft $draftFile -DraftDepth 3 -DirectIO`。复现此前的加载实验时把 `-DirectIO` 换成 `-StageWeights` 并使用对应主机副本。新版主机默认分层，复现早期张量并行需明确指定 `-Mode Tensor`。

## 复现方法

1. 两端准备同一版本的 [b12973 Windows ROCm 包](https://github.com/ggml-org/llama.cpp/releases/tag/b12973)，先确认能识别 8060S。主机保留原版，另复制一份用于测试。
2. 在 PowerShell 7.2 或更高版本运行 `./Build-Q4TP.ps1 -Variant PeerStream` 构建[副机读取补丁](peer-stream.patch)，只替换副机测试副本中的 `ggml-rpc.dll`。再运行 `./Build-Q4TP.ps1 -Variant Pipeline` 构建[主机并行加载补丁](rpc-pipeline.patch)，只替换主机测试副本中的 `llama.dll`。原始安装目录保持不变。
3. 根据[双机部署步骤](GUIDE.md)确认 USB4 地址和防火墙范围，先启动副机，再启动主机。另开一个 PowerShell 运行 `./Benchmark.ps1 -ModelAlias tp-test -PrintAnswers`。加 `-Soak` 可连续测试六次。
4. 测代码请用新启动的服务，执行 `./Benchmark.ps1 -ModelAlias tp-test -Coding -PrintAnswers`。这会先预热，再独立请求 Python 和 SQL。脚本不会执行模型生成的代码。人工审查后，在隔离环境中依照[验收步骤](GUIDE.md#coding-checks)测试。
5. 在主机使用 `./Benchmark.ps1 -ModelAlias tp-test -Coding -Soak -PrintAnswers` 连跑十题。最后一题自动检查变量是否改名、其他代码是否保持原样。早期九题使用[上一个版本](https://github.com/lettc/strix-halo-tp/tree/2aac7b6)。

**注意安全**　上游 RPC 缺少适合公开网络的安全保护。只在可信、隔离的专用直连上试验。副机脚本会临时添加仅允许对端的入站规则，异常中断后请检查规则是否已清理。

早期四组分层测试各跑六次请求，启动约 7.6 至 9.5 分钟。其中一组主机优先的测试在长文后重复报价时降到 2.90 token/s，原因未查明。各配置样本有限，未测满 256K 输入。
