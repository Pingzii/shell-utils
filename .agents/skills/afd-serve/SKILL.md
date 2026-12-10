---
name: afd-serve
description: "Deploy or reuse AFD Attention and FFN services and verify the OpenAI endpoint with safe process ownership. Use for A/F launch, readiness or API troubleshooting."
---

# AFD 双角色部署与 API

## 场景、输入与前置
用于 P3/P4，或独立服务部署与复用。输入已验收构建、模型/checkpoint/架构、卡号/rank、A/F/connector 端口、gate/quant/DBO/Graph 和运行目录。
读取 [运行契约](../afd-e2e/references/run-contract.md)、[授权](../afd-e2e/references/safety.md)。P2 不通过不启动。占用 NPU、停已有服务均需对应授权。

## 配置与启动决策
读取 `scripts/afd_serve_{F,A}.sh` 全文。它们是 DSV4 Flash TP1 CAMP2P 的启动器，不因 `MODEL_PATH` 换名就自动支持 V4.1/MiniMax/Mega。先查目标模型的 plugin 支持矩阵；缺专用参数就报告 Gap，参考历史指南制定并审核命令，不能照搬历史验证结论。
两端同模型/版本、rank 和协议 stage、gate/quant、执行模式；devices 不相交，数量匹配 rank。DBO、MXFP8 的参数存在不代表该模型/硬件组合已支持。

先检查并预约设备、API/connector 端口和共享内存，确认进程归属。设置所有配置，避免残留 export：
```bash
cd "$SHELL_UTILS_ROOT"
export MODEL_PATH SERVED_MODEL_NAME ATTN_DEVICES FFN_DEVICES ATTN_RANKS FFN_RANKS
export ATTN_PORT FFN_PORT AFD_HOST AFD_PORT MAX_MODEL_LEN MAX_NUM_SEQS MAX_NUM_BATCHED_TOKENS
export GATE_ON_ATTENTION QUANT_MODE DBO DBO_DEC DBO_PRE ENFORCE_EAGER BLOCK_SIZE KV_CACHE_DTYPE
# 值必须来自已经审阅的 config，不是仅 export 这些空变量。
# 在已预约设备、专用且可保留 PID 的两个终端分别运行，F 先启动：
bash scripts/afd_serve_F.sh
# 另一终端：
bash scripts/afd_serve_A.sh
```
用 harness 的持久进程/终端能力记录 PID、进程组、start time、容器和 command fingerprint，分别保存 F/A 日志；没有进程管理能力则人工两个终端，不虚构 daemon/start/stop 子命令。

**不要等待 FFN 完整就绪后才启动 Attention**：connector 建组可能等对端。先确认 F 正在运行且无立即失败，再启动 A；最终检查双端握手、F loop 和 A readiness。固定 sleep 不构成就绪证据。

## P4 实际请求
```bash
python3 scripts/discover_vllm_model.py --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" --model-path "$MODEL_PATH"
HOST_IP="$API_HOST" bash scripts/test_openai_api.sh "$ATTN_PORT" "$SERVED_MODEL_NAME" 'Compute 12 + 7. Reply with the answer.'
```
`/v1/models` 必须列出指定模型；P4 还要求真实 chat 的最终 `message.content` 是非空字符串。当前 smoke 对 reasoning-only 也可能 PASS，需查看响应；只见推理或 length 截断时调整合理输出预算并用已安装客户端发请求，保留响应，不将 marker 当最终回答成功。此脚本没有 `--max-tokens` 参数。

## 异常、清理与输出
端口 busy 不杀未知进程；握手停滞查两端版本、mode/gate/stage、地址和实际组；OOM 查权重/卡数、KV/上下文，不擅自关 Engram。
清理仅针对本次拥有的准确 PID/PGID，核实 start time 后优先 SIGINT/SIGTERM 并等待，保存退出码。已有服务无授权不停止；禁止按名 pkill。当前无通用受管清理脚本，超时需人工处理，不能宣称 strict cleanup 已实现。
保存 `logs/serve-F.log`、`logs/serve-A.log`、脱敏 API 响应和进程所有权记录。P3 写双端/connector 检查，P4 写模型列表及非空最终回答；两者不代表精度通过。
[启动参数索引](../../../README.md)、[常见故障](../afd-e2e/references/troubleshooting.md)。
