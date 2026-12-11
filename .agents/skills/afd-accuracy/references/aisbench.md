# 可选 AISBench 精度后端

仅在本次场景选择现有 `scripts/aisbench_run.sh` 的 accuracy 后端时读取。本后端提供固定数据集支持；数据集的选择不限制通用 skill 的模型范围，也不代表该后端适用于全部评测任务。

当前后端使用 GSM8K 的 `gsm8k_gen_0_shot_cot_chat_prompt`，全量1319题，`stream=False`、`ignore_eos=False`，并发默认128，可用 `--concurrency` 或 `CONCURRENCY` 覆盖。安装器核对内置 archive、hash 和行数。先核对场景是否确实要求这些配置；不匹配时选择已审核的其他 runner。

```bash
cd "$SHELL_UTILS_ROOT"
bash scripts/install_gsm8k.sh --required --package-dir "$AISBENCH_PACKAGE_DIR"
set -o pipefail
AISBENCH_WORK_DIR="$RUN_DIR/evidence/accuracy" bash scripts/aisbench_run.sh accuracy \
  --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" \
  --model-path "$MODEL_PATH" --max-out-len "$ACCURACY_MAX_OUT_LEN" \
  2>&1 | tee "$RUN_DIR/logs/accuracy.log"
```

该 runner 可能安装包、改共享配置和 `.bashrc`，同一安装串行运行。它没有通用 `--dataset/--limit/--threshold/--few-shot` 参数；需要不同数据集、子集或模板时，按实际评测器版本提供专用入口。输出分数及实际评分样本数按本次版本解析，没有统一 summary parser。

检查实际返回的 `finish_reason=length`、输出token数及评分器无法提取答案的数量，分别记录比例。“缺少 answer 标记”不等于发生长度截断，字符数也不是token预算。无实际停止原因时保留未知，不把猜测写成已确认的模型精度问题。
