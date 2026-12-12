# 通用 Skill 与场景配置

七个 skill 负责检查、构建、服务、评测、采集和报告的方法。具体模型、权重、架构特性、启动参数、拓扑和工作负载放在独立场景文件或用户本次任务中，按目标选择后才加载。
流程可复用；运行时支持范围仍由被测框架、模型适配和硬件能力决定。

## 当前场景入口

| 配置 | 用途 | 读取条件 |
| --- | --- | --- |
| [空白阶段配置](agent-skills.example.json) | `agent_run.py`阶段账本的通用输入 | 创建完整部署/验收run时填写 |
| [DeepSeek-V4-Flash阶段示例](../scenarios/deepseek-v4-flash.example.json) | 现有场景的服务、精度、性能及profiling参数示例 | 用户明确选择该模型后参考，实际身份字段仍需填写 |
| [DeepSeek-V4-Flash性能矩阵](../scenarios/deepseek-v4-flash-perf.example.json) | `perf_matrix.py`的AFD/混部、负载和并发计划 | 执行该场景单点/矩阵性能时使用；不是完整阶段账本格式 |

新增可共享场景在此表登记用途和消费它的工具；私有模型路径、容器、机器身份和凭据留在本次私有配置中。模板不是设备通过记录。

## 解析本次场景

1. 用户明确指定场景，或提供模型/部署要求时选择与之匹配的配置。未指定时先确认目标；不根据仓库里最近的历史文档、默认启动器或模型路径猜测。
2. 从 [空白配置模板](agent-skills.example.json) 生成本次配置。`scenarios/` 的示例只能在确认其目标匹配时参考，不自动选中。null 和空数组是待填项，不是运行默认值。
3. Agent 读取所选脚本，核对实际参数、框架版本和架构支持，再将有效配置交给 `agent_run.py init` 冻结。账本不解析场景继承、不合并覆盖、不执行脚本。
4. 需要修改目标模型、构建或服务配置时创建新 run，并保存场景来源文件、hash、命令和实际环境。

## 场景应提供的内容

| 配置项 | 含义 |
| --- | --- |
| `scenario` | 本次场景名及其来源文件；来源路径由 Agent 解析并核对 |
| `source` | 框架/插件的实际源码 SHA；版本选择不写入通用 skill |
| `source.vllm_ascend_patch_manifest` | 可选的兼容补丁清单；记录清单/补丁hash和实际dirty diff，仅有HEAD不足以识别补丁后的构建 |
| `deployment.model_path/checkpoint_revision/served_model_name` | 权重、修订、服务名称；启动前核对实际架构 |
| `deployment.kind/native_serve_script/native_serve_args/native_devices` | 原生基线选择native及单服务启动器；AFD选择afd及双角色启动器，不复用connector配置 |
| `deployment.ffn_serve_script/attention_serve_script` | 已审核 Bash 启动脚本路径；相对路径以完整 shell-utils 仓库为基准，外部路径记录实际来源 |
| `deployment.ffn_serve_args/attention_serve_args` | 原样传递的参数数组；只包含所选脚本真正支持的参数 |
| `deployment` 的其余字段 | 设备/rank、connector、传输/调度/图模式、context/batch/cache 等；具体值由场景决定 |
| `accuracy.backend/runner_script/runner_args` | 评测后端及可选 Bash runner；`runner_args` 由 Agent 从场景解析为真实参数 |
| `accuracy.dataset/sample_count/threshold_percent` | 本次评分数据集、样本量与准确率门禁；可附 baseline 和容差 |
| `accuracy.comparison_feature` | 声明本次评估的特性；非null时要求开关对照的基线证据并自动记录差值 |
| `performance` | 后端/可选 runner、实际输入输出长度、请求数、并发、重复策略和流式模式 |

脚本使用哪些环境变量同样由场景和脚本契约确定。Agent 在启动 shell 中显式设置本次值，参数用数组传递；不 eval JSON，不把配置当 shell 文本拼接，也不借用其他场景残留环境。
敏感环境通过已批准的凭据通道传递，不写入场景文件、日志或报告。

## 使用现有场景脚本

仓库保留一些已有专用启动器和历史手册。仅在所选场景明确引用、且与目标版本/架构匹配时使用；历史资料不会成为所有模型的默认步骤。
通用 `afd_prof_run.sh` 要求 `--serve-script`：即使只预览也要选定脚本，缺失时直接报错，不回退到任何预设模型。

现有精度 wrapper 的固定数据集能力见 [AISBench 后端契约](../.agents/skills/afd-accuracy/references/aisbench.md)。场景选择其他后端时，Agent 使用其真实接口；工具能力未实现的部分记录 Gap，不能仅改配置就宣称已支持。

精度下限与特性对照分别配置。关闭特性的 run 可不填写 `comparison_feature`；开启特性的候选 run 填特性标识，并按[对照契约](../.agents/skills/afd-accuracy/references/feature-comparison.md)关联基线P5结果。两组均达到绝对下限后仍报告准确率差值；`max_drop_pp` 未约定时保留null，不自动增加下降幅度限制。

多拓扑/多负载扫点采用独立[性能协议](performance-protocol.md)与矩阵profile；它是`perf_matrix.py`的输入，不直接冒充`agent_run.py`完整阶段配置。Agent将选定点的实际部署、精度前置和性能证据关联到阶段账本。性能使用stream API，精度使用general API，两个预算分别配置，不相互覆盖。
