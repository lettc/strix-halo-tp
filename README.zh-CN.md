# 双机 Strix Halo 张量并行实测

[English](README.md) · [部署步骤](GUIDE.md) · [测试细节](RESULTS.md) · [实测数据](results.csv) · [源码补丁](q4-tp-overlap.patch)

两台 Ryzen AI Max+ 395，各 128 GiB 统一内存，Windows 原生 ROCm，单根 USB4 直连，协商速率 20 Gbps。我们在 llama.cpp b12973 上测试了 50:50 张量并行，配置上下文 262,144 token。

**Qwen4 在同一份 162 token 的验收清单上，从 3.89 提升到 20.02 token/s。** 这里比较的是双机 TP 优化前后。报价题里，同一模型单机约 44.67 token/s，双机分层约 33.33 token/s，仍然快于双机 TP。

| 双机测试 | 报价题 token/s | 验收清单 token/s |
|---|---:|---:|
| Qwen4 原版 TP，已解决乱码 | 3.89 | 3.89 |
| 复用归并计算图 | 11.28 | 11.70 |
| 再让远端传输与本地计算重叠 | 18.12 | 20.02 |
| DeepSeek V4.1 Flash 1214 优化 TP | 10.33 | 11.85 |
| 再开启 DSpark 草稿预测 | 16.28 | 16.10 |

## 复现方法

1. 两端准备同一版本的 [b12973 Windows ROCm 包](https://github.com/ggml-org/llama.cpp/releases/tag/b12973)，先确认能识别 8060S。主机保留原版，另复制一份用于测试。
2. 在 PowerShell 7.2 或更高版本运行 `./Build-Q4TP.ps1`。只替换主机测试副本中的 `ggml-base.dll`。副机继续使用同版本原始 RPC 服务。
3. 根据[双机部署步骤](GUIDE.md)确认 USB4 地址和防火墙范围，先启动副机，再启动主机。另开一个 PowerShell 运行 `./Benchmark.ps1 -ModelAlias tp-test -PrintAnswers`。加 `-Soak` 可连续测试六次。
4. 对照测试时保持 `-lm none -lzm on` 和其他推理参数一致。该设置让普通权重直接加载，只给超大嵌入表保留按需映射。Qwen4 的乱码在原版上通过调整加载方式就已解决。补丁主要用于提速。

**注意安全**　上游 RPC 缺少适合公开网络的安全保护。只在可信、隔离的专用直连上试验。副机脚本会临时添加仅允许对端的入站规则，异常中断后请检查规则是否已清理。

DeepSeek 启动仍需约 12 分钟。开启 DSpark 后报价题生成速度略高于分层加 DSpark，但整题耗时 3.17 秒，分层为 2.85 秒。测试规模有限，仅验证短请求和一轮连续问答，未测试满 256K 输入。
