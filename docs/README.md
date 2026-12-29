# 使用说明书与任务导航

[仓库README：工具总索引](../README.md)提供每个脚本的用途、运行位置和副作用。本页帮助Agent决定先读什么、用哪个入口，以及维护时更新哪里。所有命令从完整仓库根目录执行；具体版本、模型和参数以本次场景及实际安装为准。

## 按任务选择最小阅读路径

| 用户目标 | 先读 | 再按需读 / 执行入口 |
| --- | --- | --- |
| 从环境到验收的完整任务 | [afd-e2e](../.agents/skills/afd-e2e/SKILL.md) | [加载与编排](agent-skills.md)、[运行记录契约](../.agents/skills/afd-e2e/references/run-contract.md) |
| 验证整套skill与脚本是否可用 | [绿区实跑任务](green-skill-test-task.md) | 从容器到profiling逐阶段取证，实际问题回写问题库 |
| 正式比较AFD与混部的BS优势区间 | [完整性能任务](afd-vs-mixed-performance-task.md) | 绿区回传逐轮/逐点表及配置，蓝区画BS曲线、比较等卡数吞吐/TPOT |
| 新建或复用容器 | [afd-container](../.agents/skills/afd-container/SKILL.md) | [能力与副作用](agent-capabilities.md)；create_container的真实参数和镜像/挂载条件 |
| 构建或复用已有安装 | [afd-build](../.agents/skills/afd-build/SKILL.md) | [当前构建目标](afd_build_target.md)、[SSL预检](afd_preflight.md)、[wheel恢复](wheel_download.md)、[最新栈对照](vllm_build_latest.md) |
| 启动AFD或原生混部 | [afd-serve](../.agents/skills/afd-serve/SKILL.md) | [场景与启动器](scenario-contract.md)、[性能部署协议](performance-protocol.md) |
| 精度验收 / 新特性精度对照 | [afd-accuracy](../.agents/skills/afd-accuracy/SKILL.md) | [AISBench后端](gsm8k.md)、[特性开关对照](../.agents/skills/afd-accuracy/references/feature-comparison.md) |
| 单点或矩阵性能 | [afd-performance](../.agents/skills/afd-performance/SKILL.md) | [单点profile配置](performance-protocol.md#单点任务怎么配置)、[API与参数映射](performance-protocol.md#评测api与参数映射)、[完整协议](performance-protocol.md) |
| 采集、解析或分析profiling | [afd-profiling](../.agents/skills/afd-profiling/SKILL.md) | [采集/离线解析](profiling.md)、[窗口与分析判据](../.agents/skills/afd-profiling/references/analysis.md) |
| 执行中遇到错误 | [问题库索引](../knowledge-base/README.md) | 按阶段/关键词只读命中条目，核对版本、修复并记录复验结果 |

按任务加载，不要求一次读七个skill或全部历史文档。已有容器、构建和精度记录可在核对身份后复用；真实运行位置、命令参数、前置证据、结果目录明确后再执行。授权按当前对话和[公共契约](../.agents/skills/afd-e2e/references/run-contract.md)处理，文档不额外扩大动作范围。

## Agent拿到任务后应交代什么

先写清本次模型/构建、容器、部署类型、设备、输入/输出长度、全局并发和重复策略，以及将修改的文件和输出位置。只跑一个性能点时筛选profile，先核对计划和启动预览；需要AFD时先F后A，原生混部使用单服务入口。

性能用stream_chat，精度用general_chat；ISL、OSL、BS、请求数和服务端调度上限分别处理。具体字段只维护在[性能协议](performance-protocol.md)及[README性能入口](../README.md#给绿区-agent性能任务入口)，这里不另存一套参数。实际配置、命令、结果和失败保留在本次run，不能将计划/静态检查写成实跑通过。

## 信息放在哪里

| 内容 | 唯一维护位置 / 索引 |
| --- | --- |
| 按任务找入口、工具用途与副作用 | [仓库README](../README.md)、本页 |
| 阶段流程、前置、执行与验收方法 | [七个skill入口](agent-skills.md#职责和入口)及所需references |
| 模型/拓扑/负载及实际参数 | [场景索引与格式](scenario-contract.md)；具体值在所选profile |
| 性能、精度、profiling的操作细节 | 对应专题协议；skill只路由到相关内容 |
| 报错、根因候选、修复和复验历史 | [问题库及模板](../knowledge-base/README.md) |
| 工具支持的调用参数 | [脚本参数登记](agent-script-contracts.json)；实际实现是脚本源码 |
| 已做/未做的验证与已知缺口 | [本地验证记录](agent-skills-validation.md)、[能力映射](agent-capabilities.md) |
| AFD与原生混部小闭环实跑反馈 | [2026-12-12报告复核](reviews/2026-12-12-green-skill-validation-review.md)：工具修复、统计口径及待补证据 |

## 其他专题与历史资料

| 主题 | 文档 | 使用范围 |
| --- | --- | --- |
| 代理与网络 | [代理说明](proxy.md) | 按当前环境定位网络/TLS问题，凭据不写进公开配置 |
| Agent工具安装 | [绿区Agent指南](green_zone_agent_serve_guide.md) | 确实需要安装对应Agent时使用，不是所有评测的前置 |
| 旧AFD性能手册 | [替代入口](afd_deepseek_v4_perf_green_runbook.md) | 已路由到当前协议，不沿用旧六卡混部配方 |
| DeepSeek-V4.1历史验证 | [验证指南](DEEPSEEK_V41_AFD_TEST_GUIDE.md) | 仅当用户选择该模型和对应版本时参考 |
| DeepSeek-V4.1历史交接 | [交接说明](DEEPSEEK_V41_HANDOFF_TO_QINGYUAN.md) | 仅用于对应工作线，不成为其他模型的默认配置 |

保留完整checkout，包含scripts、docs、scenarios、patches、knowledge-base、datasets和.agents/skills。新设备使用已核对的仓库版本；已有工作树先看本地改动，再按当前授权更新，不覆盖现场修改。

## 新增或修改内容时一起维护

| 变更 | 同步更新与检查 |
| --- | --- |
| 新增/改名脚本 | 文件头写用途、运行位置、输入/参数、输出、副作用与失败条件；更新README工具索引及脚本参数登记，删除旧引用 |
| 改CLI或实际行为 | 更新调用它的skill/reference、专题说明、能力映射和登记参数；验证受影响的真实调用，不只检查文字存在 |
| 新增/改变skill | 更新skill用途和入口、[skill索引](agent-skills.md)、必要的UI元数据及调用示例；通用层不写死某个模型的参数 |
| 新场景 / 拓扑 / 负载 | 更新场景文件和[场景索引](scenario-contract.md)，说明消费工具和支持范围；私有身份及凭据不提交 |
| 新故障 / 修复失效 | 按问题库模板新增或更新条目及索引，记录适用版本、证据和复验结果 |
| 验证完成 | 更新验证记录，分清语法/模拟/设备实跑，不把未执行部分标为通过 |

```bash
python3 scripts/validate_agent_skills.py
```

该检查核对脚本/skill索引覆盖、问题索引、相对文件引用和登记参数；它不执行构建、服务或NPU任务。文档命令另做Bash语法和只读计划/预览检查；代码行为变化运行相应测试，设备支持结论由设备实跑提供。
