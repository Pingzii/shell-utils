# AFD trace / kernel 表分析

采集命令见 [Profiling 指南](../../../../docs/profiling.md)。本参考用于已有产物的窗口核对、逐 rank 汇总、对照与归因；无需为分析已有 CSV 重启服务。

## 先建立本次工作负载的结构

在 `evidence/profiling-plan.md` 记录下列信息，并链接实际配置和日志；未知项保留未知，按本次场景确定适用字段。

| 信息 | 用途 |
| --- | --- |
| 三仓 SHA、算子构建、镜像/依赖、checkpoint、补丁 | 区分实现变化和运行配置变化 |
| A/F rank、PID、设备、原始目录/CSV 对应表 | 防止多个采集目录其实来自同一 rank |
| gate/quant/DBO、TP/DP/EP、Graph 模式 | 明确比较变量和实际消费路径 |
| 层数/MoE 层、spec decode、有效 token/shape | 建立 forward/层次数量锚点 |
| 请求数量、并发、输入/输出长度、成功/失败、请求起止时间 | 证明采样时有目标负载 |
| 目标 prefill/decode、step/层区间、时钟来源 | 防止分析 capture/warmup 或混合窗口 |

采集前让模型完成已知 warmup；HTTP 模式先确认服务就绪，再开启短窗口并发目标负载，停止后确认 flush。保留请求结果，正常请求应全部成功；故障调查则显式记录失败，不能将它写成稳态成功采集。可追加一条短请求观察尾段，但它不保证是纯 decode。
AFD schedule 可能在服务就绪前已经耗尽，不能照抄 HTTP 的开始时序。先检查 trace 内容；不满足目标窗口才调整 schedule 重采。
解析检查同时要求 `kernel_details.csv` 和 `trace_view.json`。文件/数量通过后，还要核对各 rank 的真实身份、工作负载和窗口；不以目录数量代替这些检查。

## 从数据到分析

1. **检查字段和锚点。** 看 CSV 表头、时间单位和 trace 的 step/层标记；先选一段可以解释的稳定窗口。没有显式 step 时，用源码和重复调用序列确认边界，按本次实际结构核对次数。prefill/decode、不同 token shape 和投机路径分别分析。
2. **每 rank 独立汇总。** 用 `scripts/summarize_profile.py` 生成算子 count/mean/p50/p90/总时长、shape/dtype/core 分组及原始行号。流编号从本次 CSV/trace 发现。工具接受逐实例 kernel 表，不把 `op_statistic.csv` 的平均值当逐实例样本。
3. **核对多流时间线。** 工具计算同一 CSV 窗口内 kernel 区间的并集和未覆盖区间，避免多流重叠被重复计时。通信/等待 kernel 也会覆盖时间，所以 coverage 不是设备利用率；未覆盖区间也不自动证明硬件空闲或 CPU 下发气泡。`step_trace_time` 的 Free 桶只能作线索，结合实际 kernel/CPU/同步事件判断。
4. **对齐比较组。** 先核对构建、负载、阶段、shape、rank 角色，再比较 per-call 分布；forward/层耗时另从时间线锚点测量。不同采集用各自时间戳选窗，不复用同一个绝对时间区间。count 不同先查工作量/融合/窗口；缺失组不补零，不能仅凭总时长变小声称加速。
5. **形成可核查的解释。** 每个观察给出 CSV 路径、hash、行号或 trace 事件/时间范围；再写候选原因、能推翻它的检查及未知项。用 profiler-off 的受控 A/B 测端到端收益，profiler-on 只解释其实际采样负载。

工具的 p50/p90 是**该组单 kernel 实例**的分布，不是每步/每层延迟。Markdown 展示前20个总时长组，完整字段和证据行在 JSON。输入必须是一份 rank/device 的表；若存在多个 Device ID，工具拒绝合并。CSV 没有设备列时，身份仍需 Agent 从采集映射核实。

## AFD 的具体归因检查

按场景选择适用问题；没有对应计算分支、优化或通信路径时不要求这些结构，事件名称和依赖以被测实现为准。

| 问题 | 应读的证据 | 不足以得出结论的材料 |
| --- | --- | --- |
| gate/shared 前移是否缩短 FFN 链 | F 的 recv 完成→返回发送，以及 A 的 attention 完成→routing 发布、shared→接收完成；同 step/层分别测 | 两侧算子累计时长相减 |
| shared 与远端 routed 是否重叠 | A/F 时钟对齐依据、依赖边、两段开始/结束，及完整层周期 | A 上 shared 排在 send/recv 中间；仅比较两段时长 |
| 场景采用的量化传输是否减少成本 | 激活/scale 的实际 shape/dtype、有效载荷、A2E 时序、FFN 消费路径 | 从载荷比例直接推算通信耗时；没有独立 dequant 就断言转换成本为零 |
| DBO 是否执行和产生重叠 | 场景配置的各 stage/通信组的实际调用、stage-local 输入输出、时间线，再做同构建 off/on | 启动 flag、graph capture 数量、通信组已创建 |
| 某通信 kernel 为何变长 | 调用栈/实现、payload、peer 到达和前序依赖；核对 wait 字段定义 | 按 AllGather 名字归到 MoE，或把等待算子当纯拷贝 |

同名 A2e 在 A 是发送、在 F 是接收；E2a 在 A 的观测可能包含远端计算、通信和同步等待。具体语义查被测构建。跨设备没有可靠对齐时，只报告本地链段变化，不能宣布哪一侧是关键路径。
E2a 在 A 是等待/接收FFN返回，不是A→F发送；不能把它的累计占比直接叫作A→F拷贝占比。每步重复通信先核对层结构：每层一次往返可能是顺序依赖，次数多不证明固定小包开销主导，也不能据此建议跨层合并发送。
Graph输入shape可能含padding或空行；从实际有效行数、stage/路由metadata核对真实token及发送范围，不能只按捕获shape推断每rank有效token数或线上字节。
硬件 ratio 字段可支持算力/访存候选解释，但依赖 profiler/CANN 版本、采样和算子类型；不套固定阈值。长等待和失步可能正是异常目标，保留并单列，不自动剔除。

## Step字段与采集schedule

CSV带 `Step Id` 时可用 `summarize_profile.py --step STEP_ID`，精确选择本地标记。此模式只统计有该标记的kernel，未标记工作不计入；跨度不自动等于完整forward。缺字段时报错，不能继承另一侧的step编号。
F侧没有step字段时，从自己的trace中找实际通信stream、层/请求/stage边界，选择经过核对的本地时间窗；保留边界证据和跨界kernel数量。缺少共同标记或可靠时钟对齐时，仅报告该窗口分布，不把F调用数除以A步数，不由尾部固定毫秒窗推导同一步关键路径。
插件原生默认schedule与wrapper示例不是同一配置；以启动进程真正收到的角色环境为准，用wrapper的 `--print` 保存解析后的值。Graph桶数不等于runner步数；查看trace的step标签、初始化/capture区间和请求时间，确认实际active窗口覆盖目标负载。扩大active可能产生很大的启动trace，先核对窗口，不把固定skip/active当所有场景的通用值。

## 输出与结束条件

保留 `profiling-plan.md`、请求日志、逐 rank 原始产物、解析 summary、工具输出及最终 `analysis.md`。报告至少区分：

- **Observed**：现象/变化、对应配置、范围、原始证据。
- **Hypothesis**：解释与必要条件；一个最小可证伪检查。
- **Unknown**：未对齐时钟、窗口/样本/shape 缺口、尚未完成的测量。
- **Next measurement**：下一次只改变什么，什么结果支持或推翻候选解释。

工具生成的 `analysis.md` 是含统计的分析骨架；Agent 补完上述证据判断后，才能记录 P7 的 `analysis_completed`。
需要转移产物时保留源 SHA-256、rank 映射与配置，按现有环境允许的方式归档；大 trace 优先在容器解析，仅搬运必要报告。没有工具输出之外的证据，就保留未知，不自动建议改模型/通信实现。

## 借鉴来源

从 [awesome-mindie-skills Profiling 目录](https://github.com/mindie-agent/awesome-mindie-skills#profiling) 进一步读取了以下固定版本。借鉴工作流和判读方法，本仓工具独立实现；没有引入这些仓库的机器管理、私有路径或运行时依赖。

- [ascend-profiling-analysis / core logic](https://github.com/pisceskkk/vllm-ascend-skills/blob/4e7417c3d88847a17ba6d61d6a9b748ad8e0bbc3/skills/ascend-profiling-analysis/references/core-logic.md)：归一化→分段→分组→对照→报告，保留原始行号。
- [vllm-ascend-profiling-collection](https://github.com/pisceskkk/vllm-ascend-skills/blob/4e7417c3d88847a17ba6d61d6a9b748ad8e0bbc3/skills/vllm-ascend-profiling-collection/SKILL.md)：真实负载成功、逐 rank 的 kernel/timeline 产物检查。
- [blue-vllm-profiling / analysis](https://github.com/xuchi-0808/blue-server-toolkit/blob/5707a86922713f830f1f5fea2bedbb0a0a1cdc3a/docs/vllm-profiling-analysis.md)：forward 结构锚点、分布、多流区间并集、Free 桶与通信语义误判。
- [ascend-profiling-collection](https://github.com/Yuli-yx/awesome-va-skills/blob/7d3aa5f3b55049a2f917b4ca682c1e9963033c18/.agents/skills/ascend-profiling-collection/SKILL.md)：采集与分析分工、请求/产物关联的 manifest 思路。

这些来源的具体模型数字、固定窗口长度、成功阈值和远程执行接口不是 AFD 的通用配置；目录的 definition-reviewed 也不等于本环境设备验证。
