---
name: afd-e2e
description: "Plan and carry out AFD deployment on Ascend using shell-utils, with staged evidence, accuracy gates and a final report. Use for multi-stage deployment, reuse or recovery requests."
---

# AFD 端到端编排

## 使用范围与输入
将“在这台机器部署 AFD 并测精度/性能”等目标转为 P0–P8。只做规划时输出计划，不执行系统操作。
输入为宿主/容器、SOC、镜像 digest、设备与端口、模型/checkpoint、三仓版本、A/F 拓扑、gate/quant/DBO/Graph、评测负载及用户精度标准。
模型专属内容由场景配置提供；七个 skill 共用同一套流程，不携带具体模型、架构特性、固定拓扑或历史跑分。先按[场景契约](../../../docs/scenario-contract.md)解析本次选择，再冻结完整运行配置。
先从实际脚本和已有记录读取能确定的值；只向用户询问仍缺且影响下一步的信息。精度阈值不可从历史示例猜测。

## 加载方式与前置
执行后端为 [Pingzii/shell-utils](https://github.com/Pingzii/shell-utils)。仓库提供实际部署、评测及采集脚本；本 skill 负责选择流程、核对证据和组织报告。仓库获取与目录职责见[共享入口](references/run-contract.md#shell-utils-是什么如何获取)。
先定位完整 shell-utils checkout，设置 `SHELL_UTILS_ROOT`，执行所有仓库命令前 `cd "$SHELL_UTILS_ROOT"`。
读取 [运行契约](references/run-contract.md)、[授权边界](references/safety.md) 和 [能力/Gap 清单](../../../docs/agent-capabilities.md)。
用当前 harness 的文件读取能力按需读取下表对应的 SKILL.md，再由同一 Agent 执行。skill 是说明文件，不是函数、CLI 或自动启动的子 Agent；不假设跨 skill RPC。子 skill 也可独立加载使用。

## 工作流与命令

| 阶段 | 加载的专业说明 | 必须取得的结果 |
| --- | --- | --- |
| P0 环境检查 | [afd-container](../afd-container/SKILL.md) | 实际 SOC、权限、镜像、设备占用/归属、端口、目录、待授权动作和配置契约 |
| P1 容器 | 同上 | 新建或复用的具体容器通过环境验收 |
| P2 构建 | [afd-build](../afd-build/SKILL.md) | 实际版本、导入/算子/动态库检查通过 |
| P3 服务 | [afd-serve](../afd-serve/SKILL.md) | F 先 A 后，双端和 connector 真正就绪 |
| P4 API | 同上 | 模型名匹配，实际 chat 最终 content 非空 |
| P5 精度 | [afd-accuracy](../afd-accuracy/SKILL.md) | 数据量与绝对下限通过；特性评估完成开关对照、记录差值，额外容差按用户约定执行 |
| P6 性能 | [afd-performance](../afd-performance/SKILL.md) | profiler 关闭、配置一致、成功率和指标可追溯 |
| P7 归因 | [afd-profiling](../afd-profiling/SKILL.md) | 用户要求/性能异常时另采 trace，区分观察与推断 |
| P8 报告 | 本 skill | 通过项、失败项、未运行项、证据和后续动作 |

从 [配置模板](../../../docs/agent-skills.example.json) 复制一份，用所选场景和用户输入填实际值；空值表示待确定，不是默认值。配置由 Agent 解析为已核对的命令，不会被账本自动执行或转换为脚本参数。
```bash
cd "$SHELL_UTILS_ROOT"
python3 scripts/agent_run.py --run "$RUN_DIR" init --config "$CONFIG_FILE"
python3 scripts/agent_run.py --run "$RUN_DIR" record --phase P0 --result "$P0_RESULT"
# 按表依次执行专业流程、保存证据，再 record P1 ... P7；禁止伪造通过记录。
python3 scripts/agent_run.py --run "$RUN_DIR" report
```
`RUN_DIR` 是新的绝对路径。每阶段结果 JSON 格式和指标约束见运行契约。复用也必须重新核实当前容器、加载二进制和配置，不能把旧日志直接当本次 pass。

## 失败、恢复与授权
遇错按[问题库](../../../knowledge-base/README.md)检索和核对适用条件；修复后复验，在已有写入范围内更新条目或保存问题草稿。具体报错、根因和历史修复不追加进skill。
依赖未通过就停止后续动作；不跳过 P5 做正式性能验收。独立子 skill 仍需取得相同前置证据。
容器/构建/模型版本改变时创建新 run；仅同配置失败重试才追加当前阶段 attempt。禁止自动 reset、清目录、重复 force 或无限重试。
缺必要能力时记录 blocked 和 Gap；仍写部分报告，不把模拟、收集、准备成功标为设备成功。已有授权适用时记录并继续，不重复索取相同许可。

## 验收与报告
交付 `config.json/environment.json/state.json/metrics.json/interventions.json`、分阶段 evidence/results/logs 和 `report.md`。
报告写清模型/版本/拓扑、实际运行的阶段、准确率与基线差、性能定义/重复轮次、profiling 观察/假设、未完成项。
只有本次目标内的所有必要阶段均 passed 才报告成功；未请求 P7 必须注明 not requested，不能写已完成归因。
