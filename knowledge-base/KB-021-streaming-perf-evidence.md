# KB-021 · 非流式或服务错配产生看似正常的性能数字

| 字段 | 内容 |
| --- | --- |
| 阶段 | P6 |
| 状态 | confirmed |
| 最近核对 | 2026-12-12 |
| 适用范围 | AISBench配置分流、TTFT/TPOT、SSE、API归属、共享配置及synthetic缓存 |

## 现象与搜索词

general_chat用于perf；stream=False但报告TTFT/TPOT；客户端成功而本轮API日志无POST；输入长度变了但context没变；synthetic结果受prefix caching影响。

## 诊断与原因

核对真正使用的模型配置、`--models`及请求接口。性能应使用`vllm_api_stream_chat.py`，精度继续使用`vllm_api_general_chat.py`；仅改文件名但仍强制stream=False不够。
不同AISBench版本对非流式字段处理不同，不能把某版本的退化公式套到所有版本。TTFT/TPOT为正也不证明流式：需核对请求配置、同服务SSE及内容chunk的分时到达；chunk不等于token。
同构synthetic可能命中前缀缓存，但不能据此断言每个历史结果都虚高。此类对照两侧显式关闭prefix caching，固定模型、实际长度、并发、请求数和其他参数。

## 处理与复验

按[性能协议](../docs/performance-protocol.md)运行。新runner按mode分别编辑配置，并保存脱敏配置/原文件hash；缺少stream配置时直接失败，不回退general。
用`check_stream.py`观察同端点，用`perf_matrix.py`核对本轮PID/starttime、配置、端口归属和点内POST，再用成对原生报告核对请求数与实际长度。CSV数值单位由安装版本确定，不凭量级猜单位。
共享AISBench配置串行改写，复核指纹后才恢复本工具的备份；外部改动不覆盖。缺结果、超时、OOM均保留状态与原件，不补零或用旧报告代替。

## 验证历史与来源

2026-12-12用户评审、当前仓库源码及[AISBench配置](https://github.com/AISBench/benchmark/blob/master/ais_bench/benchmark/configs/models/vllm_api/vllm_api_stream_chat.py)/[汇总器](https://github.com/AISBench/benchmark/blob/master/ais_bench/benchmark/summarizers/default_perf.py)复核。分流、配置隔离、SSE、原生结果解析和失败保留有本地模拟测试；尚未将本轮工具更新在目标NPU实跑，不能将测试fixture当作有效设备TPOT数据。
