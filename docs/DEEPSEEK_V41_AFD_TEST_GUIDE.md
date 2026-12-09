# DeepSeek-V4.1 AFD 绿区验证指南（PR #693）

本指南用于绿区 agent 在 A5 上验证 `afd-plugin` PR #693（DeepSeek-V4.1 AFD 角色拆分）。
**不 push、不提交**；遇到代码问题时允许做最小本地修复，但必须完整报告，且后续要回流到蓝区 PR。

- PR：<https://github.com/vllm-project/afd-plugin/pull/693>
- 分支/head：`pr/534-v41` / `905ce8f7`
- 目标：同步 CAMP2P、gate-on-FFN、`quant_mode=0`、text-only
- 不覆盖：Async CAM、Async Mega、PCP、DBO、bounded replay、spec decode、gate-on-Attention

## 0. 问题报告与本地修复纪律

绿区不能往蓝区/公网传文件，所以任何失败和修复都必须**手动、完整**报告。
这份指南允许在必要时做最小本地修复，但必须满足以下规则：

1. **先记录，再修复**：报错出现时，先保存完整命令、日志尾部（至少 100 行）、
   `git rev-parse HEAD`；不要在没有任何记录的情况下直接改代码。
2. **最小 patch**：只改让当前阶段跑通所必需的行；不要重构、不要顺手改无关文件。
3. **必须报告改了什么**：
   - 文件 + 行号或函数；
   - 修改前后的代码（`git diff` 全文）；
   - 修改原因（为什么这是代码缺陷而不是环境问题）；
   - 修改后重跑了哪些命令、结果如何；
   - 如果打了本地 commit，给出 commit hash；如果没有 commit，给出
     `git diff > /home/s00988495/runs/<stage>_fix.patch` 的路径。
4. **不能把本地修复当成 PR 已验证**：报告里要明确区分
   “原始 head 的结果”和“打上本地 patch 后的结果”。
5. **修不了就停**：同一失败最多尝试 1 次最小修复；仍失败则保留现场、停止后续阶段并上报。
6. **禁止**：push、上传、修改 vLLM/vLLM-Ascend 已跟踪源码、改权重、改测试预期、
   为了让指标好看改 AISBench 配置而不记录。

上报模板：

```text
阶段: A/B/C/D/E/F
head: 905ce8f7（如有本地 patch，注明 patch 文件/commit）
命令: ...
原始报错: <关键 traceback / 最后 100 行>
定位: 文件:行，为什么是代码问题
本地修改: <git diff 全文>
修改后结果: ...
是否已回流蓝区: 未回流 / 已由蓝区修复（注明新 head）
```

## 0.1 执行顺序

| 阶段 | 内容 | 是否必须 |
|---|---|---|
| A | 环境与注册检查 | 必须 |
| B | eager 启动 + curl | 必须 |
| C | graph 启动 + curl | 必须 |
| D | graph GSM8K 精度 | 必须（用于精度结论） |
| E | eager GSM8K 精度 | 时间允许时补 |
| F | graph 性能 | 必须（用于性能结论） |
| G | 归档与收尾 | 必须 |

任一步失败：保存现场，停止后续阶段并上报；允许按第 0 节做一次最小修复，但必须完整报告 diff，不能无记录地改代码或跳过阶段。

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

从 shell-utils 拉取。`SHELL_UTILS` 指向仓库根目录，脚本位于其 `scripts/` 子目录：

```bash
# 换成实际 clone 路径；不一定是 utils-
export SHELL_UTILS="${SHELL_UTILS:-/home/s00988495}"
cd "$SHELL_UTILS"
git pull
ls -l scripts/afd_serve_A.sh scripts/afd_serve_F.sh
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

Engram 只在 Attention 角色启用：官方精度/性能口径使用
`ENABLE_ENGRAM=1` 启动 A；F 不传 `--engram-config`，因为 Engram 注入发生在
decoder layer 输入侧，A 已把注入后的 hidden states 传给 F，F 只做专家计算。
`ENABLE_ENGRAM=0` 只用于链路冒烟，不能用于和 native-with-Engram 比精度。
给 F 加 `--engram-config` 只会重复注册整张表（约 94.42 GiB host/层），不改变数值。

如 checkpoint 不是该路径或量化格式不同，用环境变量覆盖，不要改脚本：

```bash
MODEL_PATH=... QUANTIZATION=ascend bash scripts/afd_serve_F.sh
MODEL_PATH=... QUANTIZATION=deepseek_v4_fp8 bash scripts/afd_serve_A.sh
```

## 3. eager 启动 + curl（B）

先设置脚本目录（按实际 clone 路径；不一定是 `utils-`）：

```bash
export SHELL_UTILS="${SHELL_UTILS:-/home/s00988495}"
ls "$SHELL_UTILS/scripts/afd_serve_A.sh" "$SHELL_UTILS/scripts/afd_serve_F.sh"
```

**F 和 A 要间隔约 8 秒背靠背启动，不要等 F ready 再起 A。**
AFD connector 有 1801 s 的 client 等待超时，F 侧只等到部分 client 就会退出。

```bash
cd "$SHELL_UTILS"
bash scripts/afd_serve_F.sh > f_v41_eager.log 2>&1 &
sleep 8
ENABLE_ENGRAM=1 bash scripts/afd_serve_A.sh > a_v41_eager.log 2>&1 &
```

只等 Attention ready：

```bash
for i in $(seq 1 180); do
  curl -fsS http://127.0.0.1:18000/v1/models >/dev/null 2>&1 && break
  sleep 10
done
```

V4.1 是 reasoning 模型，**不要用 `max_tokens=128` 的 `/v1/completions` 判空**：
理由 token 会吃满预算，text 返回空串但 HTTP 仍 200。用 chat 接口、`max_tokens>=600`：

```bash
curl -sS http://127.0.0.1:18000/v1/models | tee runs/v41_models_eager.json
curl -sS http://127.0.0.1:18000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"DeepSeek-V4.1-Flash","messages":[{"role":"user","content":"What is 1+1? Show your reasoning."}],"max_tokens":600,"temperature":0}' \
  | tee runs/v41_chat_eager.json
```

通过条件：

- 两个角色都通过 registration/config 校验；
- 没有 `requires a registered AFD model`；
- 两边 `additional-config` 都显示 `compute_gate_on_attention=false`、`quant_mode=0`；
- chat 返回 200，`choices[0].message.content` 非空（多 token）。

保存：

```bash
grep -E 'additional-config|attention role|ffn role' a_v41_eager.log f_v41_eager.log
grep -i 'engram' a_v41_eager.log f_v41_eager.log
git rev-parse --short HEAD
```

完成后 SIGINT 停两个角色，确认进程退出。

## 4. graph 启动 + curl（C）

同样背靠背启动，只等 18000：

```bash
cd "$SHELL_UTILS"
EAGER=0 bash scripts/afd_serve_F.sh > f_v41_graph.log 2>&1 &
sleep 8
EAGER=0 ENABLE_ENGRAM=1 bash scripts/afd_serve_A.sh > a_v41_graph.log 2>&1 &
```

确认启动命令含 `--compilation-config`、不含 `--enforce-eager`；然后：

```bash
curl -sS http://127.0.0.1:18000/v1/models
curl -sS http://127.0.0.1:18000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"DeepSeek-V4.1-Flash","messages":[{"role":"user","content":"What is 1+1? Show your reasoning."}],"max_tokens":600,"temperature":0}'
```

通过条件：`ACL graph replay` 出现（A 侧每 DP rank 一条）、chat 返回 200 且 content 非空。
失败保存 `a_v41_graph.log` / `f_v41_graph.log` 最后 100 行。

## 5. 精度（D/E）

使用项目统一 AISBench GSM8K：

```bash
export SHELL_UTILS="${SHELL_UTILS:-/home/s00988495}"
bash "$SHELL_UTILS/scripts/aisbench_gsm8k.sh" accuracy \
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

bash "$SHELL_UTILS/scripts/aisbench_synthetic_gen.sh" \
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
RUN_DIR=runs/v41_$(date +%Y%m%d_%H%M%S)
mkdir -p "$RUN_DIR"
# 保存：a_v41_*.log / f_v41_*.log、curl json、AISBench summary、additional-config、git rev-parse
git rev-parse HEAD > "$RUN_DIR/head.txt"
git status --short > "$RUN_DIR/git_status.txt"
git diff > "$RUN_DIR/local_changes.patch"      # 若有本地修复，必须归档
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
| `aclrtHostRegisterV2 failed: rc=107000` + `Engram shared-memory` | Engram 仍被启用：不要传 `--engram-config`；用最新 shell-utils 脚本（默认关闭），或显式 `ENABLE_ENGRAM=0`。该错误是主机内存注册失败，不是模型权重问题 |
| tokenizer/reasoning parser 报错 | 保存完整错误；如需最小修复，按第 0 节记录 diff 并上报 |
| graph capture 失败 | 记录失败阶段（capture/replay）与日志尾部，先回 eager 继续精度，不要改算子 |
| 任何代码异常 | 先保存 traceback 和现场；修不修、怎么修都按第 0 节报告，不能只报“已修复” |

## 9. 上报格式

```text
head: 905ce8f7
本地修改: 无 / <patch 文件路径、git diff 全文、commit hash>
stack: vLLM 0.34 / vLLM-Ascend 7dcdb690
checkpoint: /mnt/share/weight/DeepSeek-V4.1-Flash, quantization=?
config: 4A4F, CAMP2P, gate=false, quant_mode=0, block=128
eager curl: pass/fail
graph curl: pass/fail
graph accuracy: ? (samples=?)
eager accuracy: ? (若未跑写 not run)
graph perf: total=? token/s, output=? token/s, E2EL=?, failed=?, max_conc=?
日志与 summary 路径: ...
失败项（如有）:
  阶段:
  原始报错:
  定位:
  修改前/后 diff:
  修改后重跑结果:
  是否已回流蓝区:
```

**注意**：本指南的结论只覆盖同步 CAMP2P + gate-on-FFN + quant_mode=0；不要把它写成 Async CAM/Mega 或 PCP/DBO 的验证。任何本地 patch 都必须回流 PR，不能只留在绿区。
