# Strix Halo 实测，单机、双机分层与张量并行

[English](README.md) · [部署步骤](GUIDE.md) · [测试细节](RESULTS.md) · [实测数据](results.csv) · [源码补丁](q4-tp-overlap.patch)

两台 Ryzen AI Max+ 395，各 128 GiB 统一内存，Windows 原生 ROCm，单根 USB4 直连，协商速率 20 Gbps。推理使用 llama.cpp b12973，配置上下文 262,144 token。

**推荐单机跑 Qwen4，双机分层跑 DeepSeek。** 我们让副机先算前半段，主机负责后半段和 DSpark 草稿模型。DeepSeek 同一道报价题的生成速度从 15.68 提到 20.50 token/s，算上输入处理，首次回答用时从 3.83 降至 3.76 秒。详见[分层测试](RESULTS.md#deepseek-layer-sweep)、[逐题数据](layer-runs.csv)和[代码测试](RESULTS.md#coding)。

## 代码实测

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
| DeepSeek V4.1 Flash 1214 | **副机优先分层 20:21 + 并行加载 + DSpark** | **20.50 token/s** | 3.76 秒 |
| 同一 DeepSeek，早期对照 | 主机优先分层 55:45 + DSpark | 15.71 token/s | 2.85 秒 |
| 同一 DeepSeek | 双机优化 TP + DSpark | 16.28 token/s | 3.17 秒 |

同一报价问题，配置上下文均为 256K。Qwen4 三次输出分别为 60、64、43 token，回答长度会影响总耗时。DeepSeek 每次均为 26 token。DeepSeek 除按需映射的大表外仅模型权重就约 154 GiB，本次没有同配置的 128 GiB 单机成绩。不同模型之间不能计算双机加速比。

单机 Qwen4 只需原版 b12973 和本地权重，使用 `-Role Single`。DeepSeek 先启动副机，再在主机使用 `-Role Coordinator -Mode Layer -Placement PeerFirst -Draft $draftFile -DraftDepth 3 -StageWeights`。原版对照请省略 `-StageWeights`。新版主机默认分层，复现早期张量并行需明确指定 `-Mode Tensor`。

## 复现方法

1. 两端准备同一版本的 [b12973 Windows ROCm 包](https://github.com/ggml-org/llama.cpp/releases/tag/b12973)，先确认能识别 8060S。主机保留原版，另复制一份用于测试。
2. 在 PowerShell 7.2 或更高版本运行 `./Build-Q4TP.ps1 -Variant Layer` 构建[分层加载补丁](layer-stage.patch)。复现 TP 则选 `-Variant Tensor`。每个版本只替换主机独立测试副本中的 `ggml-base.dll`。副机使用同版本原始 RPC 服务。
3. 根据[双机部署步骤](GUIDE.md)确认 USB4 地址和防火墙范围，先启动副机，再启动主机。另开一个 PowerShell 运行 `./Benchmark.ps1 -ModelAlias tp-test -PrintAnswers`。加 `-Soak` 可连续测试六次。
4. 测代码请用新启动的服务，执行 `./Benchmark.ps1 -ModelAlias tp-test -Coding -PrintAnswers`。这会先预热，再独立请求 Python 和 SQL。脚本不会执行模型生成的代码。人工审查后，在隔离环境中依照[验收步骤](GUIDE.md#coding-checks)测试。
5. 分层使用 `-lm mmap -lzm auto`。TP 对照使用 `-lm none -lzm on`，该设置让普通权重直接加载，给超大嵌入表保留按需映射。Qwen4 的 TP 乱码在原版上通过调整加载方式就已解决。

**注意安全**　上游 RPC 缺少适合公开网络的安全保护。只在可信、隔离的专用直连上试验。副机脚本会临时添加仅允许对端的入站规则，异常中断后请检查规则是否已清理。

本轮四组分层测试各跑六次请求，启动约 7.6 至 9.5 分钟。其中一组主机优先的测试在长文后重复报价时降到 2.90 token/s，原因未查明。副机优先这次为 21.04 token/s。每种配置只跑一轮，未测满 256K 输入。
