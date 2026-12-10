---
name: afd-accuracy
description: "Evaluate an AFD service with the scenario's dataset and runner, applying configured accuracy and baseline gates before formal performance testing. Use for accuracy acceptance or regression triage."
---

# AFD 精度门禁

## 场景、输入与前置
用于 P5，或独立精度对照。输入 P4 证据、实际服务模型/checkpoint/量化/执行模式、评测器版本、数据集/样本量、输出预算、用户阈值与可选基线/容差。
先读 [公共契约](../afd-e2e/references/run-contract.md)。用户已给基线及允许下降值时，可计算最低线并记录来源，不重复询问；只有基线却没有验收规则时才询问或记录 blocked。阈值都使用 percent，基线差使用 pp。

## 流程与实际命令
确认当前服务与配置 fingerprint 一致。从[场景配置](../../../docs/scenario-contract.md)读取数据集、样本量、prompt/采样参数、输出预算和评测后端。若选择现有 AISBench 后端，读[后端契约](references/aisbench.md)并核对其固定数据集是否匹配；其他数据集使用场景提供的已审核 runner，缺入口就记录 Gap。
```bash
cd "$SHELL_UTILS_ROOT"
python3 scripts/discover_vllm_model.py --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" --model-path "$MODEL_PATH"
set -o pipefail
bash "$ACCURACY_RUNNER_SCRIPT" "${ACCURACY_RUNNER_ARGS[@]}" 2>&1 | tee "$RUN_DIR/logs/accuracy.log"
```
脚本路径、参数数组和环境由场景解析为实际值；调用前读取 runner 的真实语法和副作用，不虚构数据集/子集/阈值开关。评测器写共享配置时串行执行并保存配置快照。

## 结果判定
退出 0 仅说明命令完成。检查 summary、逐题评分和实际样本数，保存生效的模型/数据配置、评分结果、失败请求数、完整客户端命令与版本。没有统一 summary parser：按当前结果格式显式提取，不用 grep 第一个数字。
将真实 `metrics.dataset/sample_count/accuracy_percent`、评分证据和日志写入结果 JSON；`agent_run.py record --phase P5` 会检查用户阈值、样本数和可选 baseline/max_drop_pp。当前门禁支持0–100准确率；其他指标需先明确验收和记录支持，不直接冒充准确率。
不达标将 status 写 failed、保留异常样本；未知样本量/输出截断/无阈值写 blocked，停止正式性能验收。不可把失败分数改标签绕过门禁。

## 异常与授权
reasoning 截断先查 finish_reason 和预算，再决定是否同参数重测；不能将 nonempty 当正确，也不能以 reasoning 为理由忽略精度。
对照需相同题目、prompt/few-shot、tokenizer、采样参数、输出上限，尽量逐题配对；跨版本结果只作整栈对照。少量重复或差值变号不能证明无精度损失或给出损失上界。
模型/服务配置变更后新建 run，重新 P4/P5；保持模型计算、权重及评分规则一致。

## 输出与参考
输出模型/版本/量化、实际配置样本量、accuracy、baseline 差、阈值来源与 pass/fail、结果文件。独立精度任务也保存构建/服务前置证据。
[记录格式](../afd-e2e/references/run-contract.md)、[场景契约](../../../docs/scenario-contract.md)。
