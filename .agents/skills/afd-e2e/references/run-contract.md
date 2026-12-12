# 阶段记录与执行契约

## shell-utils 是什么，如何获取

执行工具仓库为 [Pingzii/shell-utils](https://github.com/Pingzii/shell-utils)，提供 Linux / Ascend 环境的容器初始化、依赖构建、A/F 服务启动、评测和 profiling 辅助工具。推理运行时由场景选择的框架和 AFD 插件提供；Agent 阅读 skill 后调用这里的实际脚本，逐阶段核对结果。

| 目录 | 用途 |
| --- | --- |
| `.agents/skills/` | 七个通用 skill 及共享参考，指导执行与验收 |
| `scripts/` | 实际 Shell/Python 工具；运行前读取目标脚本语法和副作用 |
| `scenarios/` | 明确选择后加载的场景配置，提供模型与运行参数 |
| `patches/` | 构建使用的固定来源兼容补丁、hash清单与许可 |
| `knowledge-base/` | 按需检索的问题索引、适用条件、修复与验证记录 |
| `docs/` | 工具说明、场景契约和专题资料；历史材料按场景选择 |
| `datasets/` | 特定评测后端所需的数据、校验清单及许可 |
| `tests/` | 本地回归检查，不替代设备验收 |

先检查用户提供或已存在的 checkout，记录 `git remote -v`、HEAD 和本地修改；已有目录不自动覆盖或切分支。尚未获取仓库时，将 `SHELL_UTILS_ROOT` 设为本次确定的全新绝对路径，再执行：

```bash
git clone -- https://github.com/Pingzii/shell-utils.git "$SHELL_UTILS_ROOT"
cd "$SHELL_UTILS_ROOT"
git rev-parse HEAD
```

保留完整 checkout，脚本、参考、场景及数据可能互相依赖。宿主和容器内分别核对实际可见路径；网络不可达时使用已核对来源和版本的完整副本。

## 执行位置与工具

所有实际命令从完整 shell-utils 仓库根目录运行。安装后 skill 所在目录不一定是仓库；使用用户给定或实际发现的 `SHELL_UTILS_ROOT`，核实其中存在 `scripts/`、`datasets/` 和 Git 元数据。
本体系通过当前 Agent 的文件读取、终端和进程管理工具使用脚本，不需要 skill 调用 API。

## 配置与运行目录

按[场景契约](../../../../docs/scenario-contract.md)从 `docs/agent-skills.example.json` 创建本次完整配置，填实际主机、容器 digest、完整源码 SHA、模型/checkpoint、启动脚本/参数、拓扑、全部开关、精度标准和负载。通用模板无预选模型、版本或运行参数；具体值只从本次场景取得。
样例阈值是 null，必须由用户或已批准的验收配置确定；不能用历史数字补上。
可用新目录初始化，也可接收仅有 `logs/`、`evidence/` 的本轮预取证目录；已有账本或其他文件时拒绝初始化，不覆盖旧run：

```bash
cd "$SHELL_UTILS_ROOT"
python3 scripts/agent_run.py --run "$RUN_DIR" init --config "$CONFIG_FILE"
```

goal 可取 container/build/serve/accuracy/performance/profiling/e2e。serve 包含 P4，e2e 默认到 P6；`profiling_requested=true` 才再要求 P7。不请求的后续阶段明确 not requested。
独立专业 skill 不要求把所有专业说明加载进来，但仍要复核所需前置阶段：可复用已有容器/构建/精度，注明 reused、原 run 和本次实际核对的身份；不是跳过验收。

```text
runs/<run_id>/
  config.json           冻结的意图配置；更改后必须新 run
  state.json            阶段和 attempt 指针
  environment.json      每阶段实际观测版本/设备/进程/容器
  metrics.json          各阶段结构化指标
  interventions.json    已有授权及人工干预的审计记录
  logs/                 按阶段/角色/重复分开，禁止写凭据
  evidence/             已脱敏检查、原始结果、配置与分析
  results/P0-0001.json   逐次结果，不覆盖失败 attempt
  report.md             P8 总报告；未完成仍生成部分报告
```

运行目录在宿主/容器间应使用已确认可见的挂载；不要假设相同路径自动共享。日志放在测试临时目录外，管道用 `set -o pipefail`；不要覆盖已有结果。
记录脚本仅管理本地 JSON 和门禁，不 SSH、不执行部署、不检测真实设备，也不把声明自动变成可信证据。Agent 必须核查 evidence 内容、版本与结果。

## 阶段结果

每次在 run 外或 evidence/ 下准备结果 JSON，通过 `--result` 传文件，不把多行 JSON 拼进 shell。示例 P4：

```json
{
  "status": "passed",
  "execution": "hardware",
  "mode": "fresh",
  "checks": {"models_ok": true, "chat_content_nonempty": true},
  "evidence": ["evidence/api.json", "logs/serve-A.log"],
  "environment": {"container_id": "actual-id", "afd_plugin_commit": "actual-full-sha"},
  "metrics": {}
}
```

```bash
python3 scripts/agent_run.py --run "$RUN_DIR" record --phase P4 --result "$P4_RESULT"
python3 scripts/agent_run.py --run "$RUN_DIR" status
python3 scripts/agent_run.py --run "$RUN_DIR" report
```

结果状态仅 passed/failed/blocked。模拟/static 不能通过设备门禁。evidence 必须是 run 内实际文件，拒绝绝对路径、缺文件或逃逸；外部产物先保留脱敏副本和来源，不直接链接可能变化的目录。
成功检查字段：

| 阶段 | 必需字段 |
| --- | --- |
| P0 | checks.resources_checked/config_complete |
| P1 | checks.container_ready |
| P2 | checks.imports_loaded/required_ops_loaded/required_libraries_loaded；metrics.marker=AFD_OPS_OK |
| P3 | checks.roles_alive/connector_ready；原生基线的connector_ready表示不需要connector且本轮部署就绪，证据写明部署kind |
| P4 | checks.models_ok/chat_content_nonempty |
| P5 | metrics.dataset/sample_count/accuracy_percent 与 config.accuracy 相符且达标；声明特性评估时提供 baseline_result、checks.single_feature_comparison |
| P6 | metrics.profiling_enabled=false、failed_requests=0、total_token_throughput>0、streaming为布尔值；流式还需checks.streaming_observed=true、正的ttft_ms/tpot_ms、request_count=success_requests且符合场景请求数 |
| P7 | checks.trace_available/analysis_completed，真实 trace 和分析证据 |

准确率使用0–100 percent，差值用pp。`accuracy.comparison_feature` 非null时必须按[特性对照契约](../../afd-accuracy/references/feature-comparison.md)提供基线P5结果文件及单变量复核；账本读取分数，自动计算 `accuracy_delta_pp` 并写入报告。`baseline_percent` 可作为已知基线，`max_drop_pp` 仅在用户明确设置时增加回归门禁，未给容差就只报告差值。低于绝对下限不能写 passed；先记录 failed，性能门禁保持关闭。没有绝对阈值记录 blocked。正式性能非流式时 ttft_ms/tpot_ms/itl_ms 不得填成 token 到达延迟。
上游未通过时，下游仅可记录 `blocked` 并保留阻塞证据，账本自动列出 `blocked_by`；不能记录passed或伪造已执行的failed。已有下游通过不能回写上游结果；配置/版本/服务实质改变需新 run，补丁集合改变也属于有效构建变化。保存首次失败与补丁后，在新run复核实际源码/构建；容器或其他未变前置可按契约reused，不必为记录而重建。修正同配置的失败后可以追加同阶段 attempt。状态锁冲突时先查 PID，不自动删除锁。
`init/authorize/成功record` 返回 0；失败/blocked record、未完成 status/report 返回 2（report 文件仍产生）。这不是底层命令退出码的替代。

## 问题查询与回写

遇错先保存本轮原始证据，按[问题库](../../../../knowledge-base/README.md)索引或关键词查找，只读取命中条目并核对适用范围，再按已有授权诊断、修复和复验。没有命中或出现新机制时按库内模板记录；已有条目在新版本验证失败时更新范围和结果。按仓库写入权限回写条目与索引，只读环境则在本轮保存问题草稿并报告。提交/推送遵循本次授权，问题库不额外授予系统操作权限。

## 授权与记录

实际操作前读取 [安全边界](safety.md)，使用对话中已有的明确授权；缺少时才请求对应动作与范围。
将脱敏授权依据存 `evidence/authorization.txt`，例如用户批准的容器、8 张卡、时间窗和动作；不能把代理密码或 API key 存入。

```bash
python3 scripts/agent_run.py --run "$RUN_DIR" authorize \
  --action allocate_npu --scope "$APPROVED_RESOURCE_SCOPE" \
  --evidence evidence/authorization.txt
```

action 包括 allocate_npu/container_change/force_build/source_cleanup/stop_service/host_change/tls_disable。
authorize 只是记账，不代表用户已同意；不能由 Agent 自行补一条授权文件并据此执行。
CLI 拒绝 metadata 中的凭据字段、带认证信息的 URL 和 Bearer token；不扫描/清洗原始日志，采集前仍须禁用凭据回显。不要记录 `env` 全量输出。

## P8 报告

写目标、配置 fingerprint、实际版本/设备、每阶段 pass/fail/blocked/not requested、失败首次错误、准确率与基线、原始性能轮次/统计口径、profiling 的观察/推断、授权/恢复动作和剩余 Gap。
report 根据阶段记录生成骨架；Agent 补充有证据支持的解释和可访问文件链接，不把待执行动作写成完成。
