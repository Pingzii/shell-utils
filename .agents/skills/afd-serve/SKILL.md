---
name: afd-serve
description: "Deploy or reuse AFD roles or a scenario-selected native baseline and verify the OpenAI endpoint with safe process ownership. Use for launch, readiness or API troubleshooting."
---

# AFD 双角色部署与 API

## 场景、输入与前置
用于 P3/P4，或独立服务部署与复用。输入已验收构建、模型/checkpoint/架构、卡号/rank、A/F/connector 端口、gate/quant/DBO/Graph 和运行目录。
读取 [运行契约](../afd-e2e/references/run-contract.md)、[授权](../afd-e2e/references/safety.md)。P2 不通过不启动。占用 NPU、停已有服务均需对应授权。

## 配置与启动决策
从[场景配置](../../../docs/scenario-contract.md)读取 `deployment.ffn_serve_script`、`attention_serve_script`、参数数组及环境，再读取所选脚本，核对目标架构和 plugin 支持矩阵。场景决定模型特性、权重加载、并行方式及启动参数，缺失时先补齐配置。
场景选择原生混部基线时，读取单个`native_serve_script`及参数，使用同一checkpoint/served name，核对原生插件及并行配置，不附加AFD connector。本仓 `scripts/mix_serve.sh`只适用于其声明的TP1/均匀EP场景；其他模型/拓扑先提供相应启动器。[性能协议](../../../docs/performance-protocol.md)规定对比配置和等卡数配对。
两端同模型/版本，rank、协议 stage、路由和传输配置兼容；devices 不相交，数量匹配 rank。量化或调度参数存在不代表该模型/硬件组合已支持。

先检查并预约设备、API/connector 端口和共享内存，确认进程归属。按场景声明设置环境、解析脚本路径并构造 Bash 参数数组，避免残留 export；路径和数组变量均须先赋实际值：
```bash
cd "$SHELL_UTILS_ROOT"
# 在已预约设备、专用且可保留 PID 的两个终端分别运行，F 先启动：
bash "$FFN_SERVE_SCRIPT" "${FFN_SERVE_ARGS[@]}"
# 另一终端：
bash "$ATTENTION_SERVE_SCRIPT" "${ATTENTION_SERVE_ARGS[@]}"
```
用 harness 的持久进程/终端能力记录 PID、进程组、start time、容器和 command fingerprint，分别保存 F/A 日志；没有进程管理能力则人工两个终端，不虚构 daemon/start/stop 子命令。
使用 `docker exec -d` 等后台启动时，退出0仅表示提交成功；紧接着检查本轮日志已创建、真实进程存在且身份匹配，再进入readiness等待。`/v1/models` 200后仍须通过P4真实生成并确认worker存活，启动dummy batch可能在API就绪后失败。

**不要等待 FFN 完整就绪后才启动 Attention**：connector 建组可能等对端。先确认 F 正在运行且无立即失败，再启动 A；最终检查双端握手、F loop 和 A readiness。固定 sleep 不构成就绪证据。
原生基线只启动本轮选定的一项服务，不执行双角色建组步骤；P3以所选部署的全部角色存活/就绪为准。切换拓扑前按所有权契约结束上一项部署，不能让两套服务争用设备或端口。

## P4 实际请求
```bash
python3 scripts/discover_vllm_model.py --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" --model-path "$MODEL_PATH"
HOST_IP="$API_HOST" bash scripts/test_openai_api.sh "$ATTN_PORT" "$SERVED_MODEL_NAME" 'Compute 12 + 7. Reply with the answer.'
```
`/v1/models` 必须列出指定模型；P4还要求真实chat的最终 `message.content` 是非空字符串。保存原始响应、停止原因与输出token数，按实际响应验收。

## 异常、清理与输出
遇错先查[问题库](../../../knowledge-base/README.md)，按公共契约保存证据、复验并回写。
清理仅针对本次拥有的准确 PID/PGID，核实 start time 后优先 SIGINT/SIGTERM 并等待，保存退出码。已有服务无授权不停止；禁止按名 pkill。当前无通用受管清理脚本，超时需人工处理，不能宣称 strict cleanup 已实现。
保存 `logs/serve-F.log`、`logs/serve-A.log`、脱敏 API 响应和进程所有权记录。P3 写双端/connector 检查，P4 写模型列表及非空最终回答；两者不代表精度通过。
[场景与命令契约](../../../docs/scenario-contract.md)。
