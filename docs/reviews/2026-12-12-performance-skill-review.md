# 2026-12-12 性能 Skill 评审处理记录

基线：shell-utils `7e4ab5f`。用户评审指向旧`a5-afd-*`目录和两份脚本；本地实际可修改的是本仓七个通用`.agents/skills/afd-*`及`scripts/aisbench_run.sh`。未找到的旧skill和另一份shell-utils-main不声称已修改，绿区副本更新到本仓提交后仍需复核。
保留通用skill、场景参数与问题库三层；未将私有机器/凭据或原始评审附件提交到仓库。

| 意见 | 处理位置与结果 |
| --- | --- |
| P0-1 配置/API分流 | `aisbench_run.sh`：perf→stream_chat/stream=True；accuracy→general_chat/stream=False；路径和CLI共用注册名变量，分别保存配置快照。缺stream文件直接失败。 |
| P1-1 ISL/OSL | [性能协议](../performance-protocol.md)列参数落点，记录名义与实测tokens；没有固定模板开销或跨版本num-prompts断言。 |
| P1-2 缓存 | A/F和原生启动器提供PREFIX_CACHING，默认0；矩阵核对实际关闭标志。历史数据是否受缓存影响需按原配置判断。 |
| P1-3 context | 写配置前按API/已核实显式上限取较小值检查；profile预留名义余量，结果再检查实际token总数。候选context不是设备容量保证。 |
| P1-4 拓扑 | 独立性能profile定义四种AFD与两种混部；`check_topology.py`读取真实专家数，检查所选TP1/均匀EP协议。 |
| P1-5 原生基线 | `mix_serve.sh`启动一个原生完整模型服务（可能多个进程），不载入AFD插件/connector。 |
| P1-6 KV估算 | 按独立DP副本计算完整序列容量估计，记录UNKNOWN/QUEUED_ESTIMATE；不把排队点冒充相同物理decode batch。 |
| P1-7 等卡数 | 摘要只配同负载/并发/卡数；当前256专家均匀EP协议下4A2F无六卡基线。该限制不是所有后端的通用结论。 |
| P1-8 模型路径 | 私有profile为模型/checkpoint、served name和版本的唯一来源，启动与bench共用；模板不填真实权重路径。 |
| P1-9 精度预算 | 精度general-chat保持独立预算，选定V4示例为2048；eager/Graph/特性对照同预算，性能OSL不覆盖它。 |
| P1-10 口令 | 本地不存在评审所指旧部署skill；通用模板不放认证URL/口令，凭据从批准通道/环境传递；不复制原评审中的凭据。 |
| P2-1 容器 | profile填实际容器身份，无预选私有容器。 |
| P2-2 安装路径 | 根据当前Python的ais_bench模块定位，不写死site-packages。 |
| P2-3 格式 | 当前精度skill无旧错误片段；更新后的Markdown检查相对引用。 |
| P2-4 sweep/快照 | `perf_matrix.py`有计划、按部署/负载扫点、repeat选择、失败attempt/续跑、原生解析、summary/comparison；保留config、版本、时间、HBM和原始日志。 |
| P2-5 服务归属 | 前台启动检查占用端口；扫点复核PID/starttime、命令、设备/插件、监听祖先及本轮POST窗口。失败停止当前子矩阵，不杀未知进程。 |
| P2-6 公共事实源 | 参数在场景profile，方法在性能协议，故障条目在KB-021；旧长runbook改为指向规范入口。 |

## 验收口径的修正

- 正的TTFT/TPOT不是流式证明；先取得同服务SSE内容chunk及到达记录，再核对实际模型配置、原生请求计数/长度和时延单位。chunk不等于token。
- 不同AISBench版本的非流式行为不同，不能一概称所有非流式TPOT都会按某个公式退化。
- 缓存可能偏置合成负载，不能没有原配置就宣布所有历史结果虚高。
- 排队点保留用户侧吞吐/时延意义；不能解释为等物理batch的纯kernel结论。
- 本地模拟验证与设备验收分开。正式流式TPOT、拓扑可部署性、长context容量和三种负载的性能区间仍需绿区实际执行。

本地验证结果见[验证记录](../agent-skills-validation.md)。目标设备尚未执行本次更新；不将本地HTTP/CSV fixture称作NPU跑分。
