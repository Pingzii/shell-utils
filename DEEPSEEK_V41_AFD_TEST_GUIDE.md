# DeepSeek-V4.1 AFD 绿区验证指南（PR #693）

本指南用于绿区 agent 在 A5 上验证 `afd-plugin` PR #693（DeepSeek-V4.1 AFD 角色拆分）。
只做验证，**不修改仓库代码、不 push、不提交**。

- PR：<https://github.com/vllm-project/afd-plugin/pull/693>
- 分支/head：`pr/534-v41` / `905ce8f7`
- 目标：同步 CAMP2P、gate-on-FFN、`quant_mode=0`、text-only
- 不覆盖：Async CAM、Async Mega、PCP、DBO、bounded replay、spec decode、gate-on-Attention

## 0. 执行顺序

| 阶段 | 内容 | 是否必须 |
|---|---|---|
| A | 环境与注册检查 | 必须 |
| B | eager 启动 + curl | 必须 |
| C | graph 启动 + curl | 必须 |
| D | graph GSM8K 精度 | 必须（用于精度结论） |
| E | eager GSM8K 精度 | 时间允许时补 |
| F | graph 性能 | 必须（用于性能结论） |
| G | 归档与收尾 | 必须 |

任一步失败：保存现场，停止后续阶段并上报；不要为了通过去改代码或跳过阶段。

## 1. 环境与注册（A）

```bash
cd /home/s00988495/AFD/afd-plugin
git fetch https://github.com/vllm-project/afd-plugin.git pull/693/head:pr-693
git checkout pr-693
git log --oneline -1        # 应为 905ce8f7

python - <<'PY'
import afd_plugin
from afd_plugin import _MODEL_REGISTRATIONS
print("afd_plugin:", afd_plugin.__file__)
print("DeepseekV41ForCausalLM:", "DeepseekV41ForCausalLM" in _MODEL_REGISTRATIONS)
PY

python -c "import vllm, vllm_ascend; print(vllm.__version__)"
python -c "import torch, torch_npu; print(torch.npu.device_count())"
npu-smi info | head -20
```

通过条件：

- `afd_plugin.__file__` 指向当前 checkout；
- `DeepseekV41ForCausalLM: True`；
- vLLM 0.34 / vLLM-Ascend `7dcdb690`；
- 8 张 A5 die 可见，Attention/FFN 各 4 张空闲。

## 2. 启动脚本

从 shell-utils 拉取：

```bash
cd /home/s00988495/utils-
git pull
ls -l afd_serve_A.sh afd_serve_F.sh
```

默认值：

```text
MODEL_PATH=/mnt/share/weight/DeepSeek-V4.1-Flash
SERVED_MODEL_NAME=DeepSeek-V4.1-Flash
Attention: devices 0-3, port 18000
FFN:       devices 4-7, port 18010
CAMP2pAFDConnector, gate=false, quant_mode=0
block-size 128, DP4/TP1, eager 默认
```

如 checkpoint 不是该路径或量化格式不同，用环境变量覆盖，不要改脚本：

```bash
MODEL_PATH=... QUANTIZATION=ascend bash afd_serve_F.sh
MODEL_PATH=... QUANTIZATION=deepseek_v4_fp8 bash afd_serve_A.sh
```

## 3. eager 启动 + curl（B）

```bash
cd /home/s00988495/utils-
bash afd_serve_F.sh > f_v41_eager.log 2>&1 &
# 等 FFN ready（或日志到 connector rendezvous）
bash afd_serve_A.sh > a_v41_eager.log 2>&1 &
```

等 Attention ready 后：

```bash
curl -sS http://127.0.0.1:18000/v1/models | tee runs/v41_models_eager.json
curl -sS http://127.0.0.1:18000/v1/completions -H 'Content-Type: application/json' \
  -d '{"model":"DeepSeek-V4.1-Flash","prompt":"Who are you?","max_tokens":8,"temperature":0}' \
  | tee runs/v41_curl_eager.json
```

通过条件：

- 两个角色都通过 registration/config 校验；
- 没有 `requires a registered AFD model`；
- 两边 `additional-config` 都显示 `compute_gate_on_attention=false`、`quant_mode=0`；
- completion 返回 `choices`。

保存：

```bash
grep -E 'additional-config|attention role|ffn role' a_v41_eager.log f_v41_eager.log
git rev-parse --short HEAD
```

完成后 SIGINT 停两个角色，确认进程退出。

## 4. graph 启动 + curl（C）

```bash
EAGER=0 bash afd_serve_F.sh > f_v41_graph.log 2>&1 &
# 等 FFN ready
EAGER=0 bash afd_serve_A.sh > a_v41_graph.log 2>&1 &
```

确认启动命令含 `--compilation-config`、不含 `--enforce-eager`；然后：

```bash
curl -sS http://127.0.0.1:18000/v1/models
curl -sS http://127.0.0.1:18000/v1/completions -H 'Content-Type: application/json' \
  -d '{"model":"DeepSeek-V4.1-Flash","prompt":"Who are you?","max_tokens":8,"temperature":0}'
```

通过条件：ACL graph capture 成功、completion 200。失败保存 `a_v41_graph.log` / `f_v41_graph.log` 最后 100 行。

## 5. 精度（D/E）

使用项目统一 AISBench GSM8K：

```bash
SHELL_UTILS=/home/s00988495/utils-
bash "$SHELL_UTILS/aisbench_gsm8k.sh" accuracy \
  /mnt/share/weight/DeepSeek-V4.1-Flash \
  DeepSeek-V4.1-Flash 18000 2048
```

- graph 服务下跑一次（D）；
- 时间允许时，eager 服务下用**完全相同参数**再跑一次（E）；
- 记录：AISBench 版本、dataset/config 路径、样本数（应为 1319）、accuracy、`max_out_len=2048`、服务 `additional-config`；
- 两次必须使用同一 `max_out_len`，不能一次 2048、一次 32。

V4.1 是 reasoning 模型，`max_out_len` 太小会大量 `finish_reason=length`，不构成有效精度结论。

## 6. 性能（F）

graph 服务下、profiler 关闭：

```bash
unset AFD_NPU_ATTENTION_PROFILER_ENABLE AFD_NPU_FFN_PROFILER_ENABLE

bash "$SHELL_UTILS/aisbench_synthetic_gen.sh" \
  /mnt/share/weight/DeepSeek-V4.1-Flash \
  DeepSeek-V4.1-Flash 18000 8192 32 128 128
```

记录：

- total token throughput、output token throughput、E2EL、TTFT/TPOT（若 stream=false，TTFT 等于 E2EL，不要当首 token 延迟）；
- 成功/失败请求数、Max Concurrency；
- 服务 `additional-config`、`git rev-parse`、AISBench 配置路径；
- 与同机 MiniMax/DSV4 的同口径结果放同一张表。

本负载是 128 请求 × 8192 输入 / 32 输出，total token throughput 主要反映 prefill，不要当纯 decode 速率。

## 7. 归档与收尾（G）

```bash
mkdir -p runs/v41_$(date +%Y%m%d_%H%M%S)
# 保存：a_v41_*.log / f_v41_*.log、curl json、AISBench summary、additional-config、git rev-parse
```

停止顺序：先 Attention 再 FFN（SIGINT），确认 8 个 die 释放、18000/18010/6239 空闲。

## 8. 常见失败与处理

| 现象 | 处理 |
|---|---|
| `requires a registered AFD model` | 没在 `pr-693` 或安装路径不对；检查 `afd_plugin.__file__` 与 `_MODEL_REGISTRATIONS` |
| quantization 不匹配 | 用 `QUANTIZATION=ascend` 或 `deepseek_v4_fp8` 覆盖后重试，记录实际值 |
| OOM | 停止并上报；不要在绿区改 rank 或删参数；由蓝区决定 1A1F/其它切分 |
| `compute_gate_on_attention` mismatch | A/F 必须都为 false，检查两边 `additional-config` |
| replay 相关拒绝 | 确认脚本带 `--no-swa-bounded-replay` |
| tokenizer/reasoning parser 报错 | 保存完整错误，不要自行删参数；反馈蓝区改脚本 |
| graph capture 失败 | 记录失败阶段（capture/replay）与日志尾部，先回 eager 继续精度，不要改算子 |

## 9. 上报格式

```text
head: 905ce8f7
stack: vLLM 0.34 / vLLM-Ascend 7dcdb690
checkpoint: /mnt/share/weight/DeepSeek-V4.1-Flash, quantization=?
config: 4A4F, CAMP2P, gate=false, quant_mode=0, block=128
eager curl: pass/fail
graph curl: pass/fail
graph accuracy: ? (samples=?)
eager accuracy: ? (若未跑写 not run)
graph perf: total=? token/s, output=? token/s, E2EL=?, failed=?, max_conc=?
日志与 summary 路径: ...
```

**注意**：本指南的结论只覆盖同步 CAMP2P + gate-on-FFN + quant_mode=0；不要把它写成 Async CAM/Mega 或 PCP/DBO 的验证。
