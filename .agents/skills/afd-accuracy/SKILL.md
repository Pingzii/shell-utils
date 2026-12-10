---
name: afd-accuracy
description: "Run GSM8K against an AFD service and apply user-configured accuracy and baseline gates before formal performance testing. Use for accuracy acceptance or regression triage."
---

# AFD GSM8K 精度门禁

## 场景、输入与前置
用于 P5，或独立精度对照。输入 P4 证据、实际服务模型/checkpoint/量化/执行模式、AISBench 版本、数据集/样本量、输出预算、用户阈值与可选基线/容差。
先读 [公共契约](../afd-e2e/references/run-contract.md)。用户已给基线及允许下降值时，可计算最低线并记录来源，不重复询问；只有基线却没有验收规则时才询问或记录 blocked。历史 95.x 或“允许约 1pp”不是通用合格线。阈值都使用 percent，基线差使用 pp。

## 流程与实际命令
确认当前服务与配置 fingerprint 一致；读取 `scripts/aisbench_run.sh` 和 [数据说明](../../../docs/gsm8k.md)。它可能安装 AISBench、修改共享模型配置和 `.bashrc`；先确认容器环境写入范围，不能和另一配置写入并行。
```bash
cd "$SHELL_UTILS_ROOT"
python3 scripts/discover_vllm_model.py --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" --model-path "$MODEL_PATH"
bash scripts/install_gsm8k.sh --required --package-dir "$AISBENCH_PACKAGE_DIR"
set -o pipefail
AISBENCH_WORK_DIR="$RUN_DIR/evidence/gsm8k" bash scripts/aisbench_run.sh accuracy \
  --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" \
  --model-path "$MODEL_PATH" --max-out-len "$ACCURACY_MAX_OUT_LEN" \
  2>&1 | tee "$RUN_DIR/logs/accuracy.log"
```
安装器校验内置 archive/hash/1319 测试行；现有 runner 使用 `gsm8k_gen_0_shot_cot_chat_prompt`、非流式、accuracy `ignore_eos=False`，并发默认128。不要虚构 `--limit/--threshold/--few-shot` 参数。若用户需要不同子集/并发/模板，先按实际 AISBench 版本编写并审核专用配置，将其列为超出现有 wrapper 的路径。

## 结果判定
退出 0 仅说明命令完成。检查 summary、逐题评分和实际样本数，保存生效的模型/数据配置、评分结果、失败请求数、完整客户端命令与版本。没有统一 summary parser：按当前结果格式显式提取，不用 grep 第一个数字。
将准确率、样本量和 dataset 写入结果 JSON：
```json
{"status":"passed","execution":"hardware","evidence":["evidence/gsm8k-summary.json","logs/accuracy.log"],"metrics":{"dataset":"gsm8k","sample_count":1319,"accuracy_percent":95.6}}
```
95.6 只是格式示例，不是阈值或实测。`agent_run.py record --phase P5` 会检查用户阈值、样本数和可选 baseline/max_drop_pp。
不达标将 status 写 failed、保留异常样本；未知样本量/输出截断/无阈值写 blocked，停止正式性能验收。不可把失败分数改标签绕过门禁。

## 异常与授权
reasoning 截断先查 finish_reason 和预算，再决定是否同参数重测；不能将 nonempty 当正确，也不能以 reasoning 为理由忽略精度。
对照需相同题目、prompt/few-shot、tokenizer、采样参数、输出上限，尽量逐题配对；跨版本结果只作整栈对照。重复两次或正负符号变化不能推导“量化损失 ≤1pp”。
模型/服务配置变更后新建 run，重新 P4/P5；不自动修改权重、关闭 Engram 或改评分器。

## 输出与参考
输出模型/版本/量化、1319 或实际配置样本、accuracy、baseline 差、阈值来源与 pass/fail、结果文件。独立精度任务也保存构建/服务前置证据。
[记录格式](../afd-e2e/references/run-contract.md)、[评测说明](../../../docs/gsm8k.md)。
