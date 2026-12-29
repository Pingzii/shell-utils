# shell-utils

面向 Linux / Ascend 环境的容器初始化、AFD 构建与启动、AISBench 评测和诊断工具集。

**先按任务选脚本，再读该脚本开头的使用示例。** 下文命令都从仓库根目录执行；示例中的镜像名、IP、模型路径和目录名需要按实际环境替换。Shell 工具使用 Bash；服务发现、Agent 运行记录和静态校验工具使用 Python。

**使用说明书从[任务导航](docs/README.md)进入。** 它按容器、构建、AFD/混部服务、精度、性能和profiling列出最小阅读路径，并说明新增工具时要同步维护哪些索引。下面的脚本表是工具目录，具体操作按对应专题执行。

## Agent 端到端部署

默认AFD构建已切到vLLM 0.36.0与配套Ascend固定提交，默认AFD来源为上游main。
精确源码、torch/torch-npu、Triton dev版本及0.34历史复现边界见
[当前构建目标](docs/afd_build_target.md)。这不升级已有容器，也不迁移旧GLM分支。

新增 **`afd-e2e` 主 skill + 6 个专业 skill**，位于 [`.agents/skills/`](.agents/skills/afd-e2e/SKILL.md)。Agent 按环境检查 → 容器 → 构建 → A/F 服务/API → 精度 → 性能 → 按需 Profiling 推进；精度未通过会阻断正式性能验收。

参见 [架构、加载方式与完整调用示例](docs/agent-skills.md)、[现有工具与 Gap 映射](docs/agent-capabilities.md)。[运行记录工具](scripts/agent_run.py) 只管理阶段证据、门禁和报告，不执行远程部署。当前脚本的 TLS、force 清理、资源隔离和评测版本适配限制均已明确记录，不会因加载 skill 而自动获得授权。

需要验证这套工具是否能在现场跑通时，使用[绿区七个skill实跑任务](docs/green-skill-test-task.md)：按任务分阶段取证，检查参数改写、AFD/原生对照和profiling采集/解析/分析，并回写问题库。
需要正式测量AFD与混部的BS优势区间时，使用[完整性能矩阵任务](docs/afd-vs-mixed-performance-task.md)：绿区按三种负载、四种AFD拓扑及4/8卡基线采集，回传逐轮表、逐点表、配置和失败清单；蓝区画图并比较吞吐与TPOT。

执行中遇错先查[问题库](knowledge-base/README.md)：按阶段和报错关键词检索，核对适用条件后诊断、修复与复验。新问题按库内模板记录并更新索引；skill保持流程与验收，具体故障和历史修复集中维护。

## 给绿区 Agent：性能任务入口

用户给出“AFD或混部、输入/输出长度、BS”时，读取[性能skill](.agents/skills/afd-performance/SKILL.md)和[性能协议](docs/performance-protocol.md)，从已核对的环境继续。已有容器/构建可复用，先记录实际身份；只测性能不需要默认新建容器或执行`--force`。

1. 选择与目标模型匹配的场景，填写实际模型、容器、源码/补丁、AISBench版本和精度依据；历史模型手册不是默认配置。原生混部和AFD共用权重、负载及评测接口。
2. 单点任务先按[单点配置说明](docs/performance-protocol.md#单点任务怎么配置)筛选profile：仅保留指定部署、负载和`batch_sizes`。`run`会遍历profile中的全部BS；它没有`--batch-size`参数。
3. 先运行`perf_matrix.py plan`和`serve --print`核对预览。AFD在两个终端先F后A；混部只运行`--role mix`。前台服务启动后持续运行是正常状态。端口/PID、真实生成、精度依据和预热核对完成后，再用协议中的服务证据执行`run`。
4. 配置修改按下表分工。启动、评测都读取同一profile，保存生效配置与每轮结果；框架版本或服务配置变更需重新核对证据。异常按问题库处理。

| 用户参数 / 模式 | 实际修改位置 |
| --- | --- |
| 性能API、BS、输出预算 | `aisbench_run.sh perf`修改安装目录下的`vllm_api_stream_chat.py`：`stream=True`、`batch_size=BS`、`max_out_len=OSL`、`request_rate=0`、`generation_kwargs.ignore_eos=True` |
| 输入/输出长度、总请求数 | 修改`datasets/synthetic/synthetic_config.py`的Input/Output MinValue与MaxValue、RequestCount；请求数与BS分别配置 |
| 精度API与预算 | `accuracy`单独修改`vllm_api_general_chat.py`，`stream=False`、正常EOS；预算来自`accuracy.max_out_len` |
| AFD拓扑和服务限制 | profile传参给`afd_serve_A.sh`/`afd_serve_F.sh`：设备、两端rank、context、每DP调度上限、缓存及执行模式 |
| 原生混部拓扑和服务限制 | profile传参给`mix_serve.sh`：单服务DP/TP/EP、context和缓存；加载Ascend原生插件集合（含模型注册），不加载afd、不附加AFD connector |

BS是客户端全局并发，`max_num_seqs`是服务端每DP调度上限；`--context-limit`只做检查，不会扩大已运行服务的context。共享AISBench配置串行修改，模型名/地址与实际服务一致。
结果读取原生CSV/JSON，保留total/output吞吐、TPOT与TTFT、请求计数及实测长度。核对真实SSE、时延单位和当前服务日志后才接受延迟指标；排队/OOM/失败单列。[性能协议](docs/performance-protocol.md)提供等卡数对照、续跑和汇总方法；自动恢复配置由矩阵执行器负责，单次wrapper保留备份。

## 目录与运行约定

```text
README.md   工具索引、常用流程、agent 调用说明
.agents/skills/  七个通用 Agent skill 及共享执行契约
scenarios/  按需选择的模型与部署场景配置
patches/    固定来源/hash的依赖兼容补丁及许可
knowledge-base/  问题索引、诊断、修复及验证记录，按需检索
scripts/    容器、构建、服务、评测及 Agent 记录/校验工具
docs/       专题指南与历史实验/交接说明
datasets/   GSM8K 压缩包、校验清单和许可，精度测试需要保留
tests/      不依赖真实 NPU 的回归测试
```

- 大多数工具在 Ascend 容器内执行；创建容器在宿主机执行，评测在能访问服务的环境执行。
- `proxy.sh` 和 `detect_soc.sh` 需要 **source**，才能把环境变量留在当前 shell。
- 不要只复制一个主脚本：构建依赖同目录辅助脚本，精度评测还依赖 `datasets/`。
- `AFD_HOME_NAME=my_afd` 对应共享目录 `/home/my_afd`；AFD 构建目录默认是其下的 `AFD/`。构建可用 `AFD_ROOT` 覆盖完整路径。
- `create_container.sh` 将真实 Git 仓库部署到所选目录的 `shell-utils/`，包含 `.git`，可执行 `git pull --ff-only`。优先从本机完整仓库的 `main` 克隆，`origin` 默认指向 GitHub；没有本地 Git 仓库时需要网络/代理。可用 `AFD_SHELL_UTILS_REPO` 覆盖 origin 地址。
- 已有 Git 仓库不自动更新、不覆盖本地修改。旧的无 `.git` 文件副本会先整体备份到 `shell-utils.backup.*/shell-utils/`，再切换为真实仓库；代理凭据和缓存迁移到 `scripts/`，旧脚本修改保留在备份中供手工合并。

## 每个脚本做什么

### 容器、代理与环境

| 脚本 | 主要用途 | 运行位置 / 方式 | 会产生的变化 |
| --- | --- | --- | --- |
| [create_container.sh](scripts/create_container.sh) | 创建或启动 Ascend Docker 容器，部署工具，初始化 shell | 宿主机 / `bash` | `--no-enter`或无TTY时初始化后返回；有TTY可进入shell |
| [proxy.sh](scripts/proxy.sh) | 解析代理，配置 Shell、Git、pip 和 CMake | 宿主机或容器 / `source` | 代理环境变量、用户 pip 与全局 Git 配置；交互凭据默认可保存 |
| [resolve_proxy_ip.sh](scripts/resolve_proxy_ip.sh) | 发现并探测代理，返回完整 `HOST:PORT` | 代理可达环境 / `bash` | 默认读写地址缓存；`--no-cache` 可关闭缓存 |
| [detect_soc.sh](scripts/detect_soc.sh) | 从实际 NPU 探测并导出 `SOC_VERSION` | NPU 可见的容器 / `source` | 当前 shell 的 SOC 环境变量，不写配置文件 |
| [check_host_uva.py](scripts/check_host_uva.py) | 场景需要host-offload时检查设备核读取注册宿主内存的能力 | 已分配空闲NPU的容器 / Python、torch_npu及匹配Triton | **实际分配NPU张量、注册宿主共享内存并执行kernel**；按需调用，不作为只读预检默认运行 |
| [init_container_ssh.sh](scripts/init_container_ssh.sh) | 安装并启动容器 SSH，配置 root 密码登录 | 支持 yum 的容器 / root + `bash` | 软件包、root 密码、sshd 配置、host key；监听容器端口22 |
| [update_container_bashrc.sh](scripts/update_container_bashrc.sh) | 为旧容器更新六个常用别名，并部署 GSM8K | 已安装 AISBench 的容器 / `bash` | 备份/修改 `~/.bashrc` 与 AISBench 数据目录；需手动 source 生效 |

### 构建、服务、评测与辅助工具

| 脚本 | 主要用途 | 运行位置 / 方式 | 输出或影响 |
| --- | --- | --- | --- |
| [fetch_whl.sh](scripts/fetch_whl.sh) | 断点续传预取大 wheel，验证大小、ZIP CRC 和包信息 | 可访问下载源的环境 / `bash` | 持久 `.part` 缓存，校验通过才生成完整 wheel；不安装包 |
| [afd_build_and_compile.sh](scripts/afd_build_and_compile.sh) | 构建 AFD 推理栈：vLLM、vLLM-Ascend、afd-plugin | Ascend 容器 / `bash` | 源码、Python 包、AFD 算子、日志与 build stamp |
| [apply_ascend_patches.py](scripts/apply_ascend_patches.py) | 核对基线、清单hash并应用固定兼容补丁 | 构建源码环境 / Python标准库 | 修改清单指定的源码，保留现有改动；由场景和构建流程选择 |
| [afd_preflight.sh](scripts/afd_preflight.sh) | 检查 SSL、动态库和实际 HTTPS 下载通路 | 容器；或宿主机加 `-c` / `bash` | 终端检查项，可选 JSON 报告；单独执行不修复 |
| [afd_ssl_fix.sh](scripts/afd_ssl_fix.sh) | OpenSSL 冲突的检查、方案预览、隔离修复与撤销 | 容器；或宿主机加 `-c` / `bash` | `apply` 生成独立包装器和 `env.sh`，不覆盖系统库 |
| [afd_serve_F.sh](scripts/afd_serve_F.sh) | 启动 AFD FFN 角色，先于 Attention 启动 | 已构建的 Ascend 容器 / `bash` | 前台服务；默认卡4–7、端口18010 |
| [afd_serve_A.sh](scripts/afd_serve_A.sh) | 启动 AFD Attention 角色，接收客户端请求 | 已构建的 Ascend 容器 / `bash` | 前台服务；默认卡0–3、API 端口18000 |
| [aisbench_run.sh](scripts/aisbench_run.sh) | GSM8K general_chat精度 / synthetic stream_chat性能 | 可访问目标 API 的环境 / `bash` | 可安装 AISBench，改共享配置/别名，保存配置快照 |
| [perf_matrix.py](scripts/perf_matrix.py) | 性能矩阵计划、前台启动、已有服务扫点/续跑及等卡数摘要 | 已核对场景的Linux容器 / Python | 不SSH、不自动占卡或停服；串行写AISBench配置并核对后恢复 |
| [mix_serve.sh](scripts/mix_serve.sh) | 选定TP1/均匀EP场景的原生混部服务 | Ascend容器 / `bash` | 前台启动完整模型，默认关闭prefix caching |
| [check_topology.py](scripts/check_topology.py) | 校验选定TP1/均匀EP协议的设备和rank配置 | 可读checkpoint配置的环境 / Python标准库 | 只读JSON输出；是启动器/矩阵的共用检查，不验证设备容量 |
| [check_stream.py](scripts/check_stream.py) / [read_aisbench_perf.py](scripts/read_aisbench_perf.py) | SSE内容chunk观察 / 原生CSV与JSON指标解析 | Python标准库 | probe发短请求；解析须声明当前版本时延单位 |
| [discover_vllm_model.py](scripts/discover_vllm_model.py) | 发现真实服务端口、模型名和本机权重路径 | 可访问服务的环境 / `python3` | stdout JSON，失败信息在 stderr；不安装或修改服务 |
| [install_gsm8k.sh](scripts/install_gsm8k.sh) | 校验并部署内置 GSM8K，不联网下载数据 | AISBench 环境 / `bash` | `ais_bench/datasets/gsm8k/`，不同旧数据先备份 |
| [test_openai_api.sh](scripts/test_openai_api.sh) | OpenAI 兼容模型列表与聊天接口冒烟检查 | 可访问 Attention API 的环境 / `bash` | 回复、finish_reason、usage；不是精度/性能基准 |
| [afd_prof_run.sh](scripts/afd_prof_run.sh) | 启用 plugin profiler 并启动一个 AFD 角色 | NPU 容器 / `bash` | 必须以 `--serve-script` 指定场景启动器；先 F 后 A；`--print` 只预览 |
| [prof_env_attn.sh](scripts/prof_env_attn.sh) / [prof_env_ffn.sh](scripts/prof_env_ffn.sh) | 分别设置 A/F profiler 环境 | 实际启动角色的 shell / `source` | 共用 `prof_env.sh`；参数化根目录、schedule，不修改已运行 worker |
| [prof_env.sh](scripts/prof_env.sh) | 上述两个角色环境入口的共用实现 | 启动角色的shell / `source` | 优先使用角色入口；只导出采集环境，不负责启动或停服 |
| [parse_profiles.py](scripts/parse_profiles.py) | 离线 analyse、产物和数量检查 | 匹配 torch_npu 的容器 / `python3` | `--check-only` 无 NPU 导入；缺侧/缺产物/空产物/数量不符返回非零 |
| [summarize_profile.py](scripts/summarize_profile.py) | 选取kernel窗口、逐rank汇总与两组对照 | 离线环境 / Python标准库 | 输出来源/hash及统计；不自动校时，也不把统计直接解释成根因 |
| [agent_run.py](scripts/agent_run.py) | 管理阶段证据、门禁、attempt和报告 | 本地运行目录 / Python标准库 | 写JSON账本；不执行部署、不替代原始证据核验 |
| [validate_agent_skills.py](scripts/validate_agent_skills.py) | 检查工具/skill/问题库索引、引用与登记参数 | 本地检查环境 / Python、PyYAML | 只读静态检查；不执行构建或占用NPU |
| [vllm_build_latest.sh](scripts/vllm_build_latest.sh) | 构建两个上游 main，作为独立对照栈 | 专用 Ascend 容器 / `bash` | 替换当前 Python 的 vLLM/vLLM-Ascend，不装 afd-plugin |
| [deploy_green_zone_agent.sh](scripts/deploy_green_zone_agent.sh) | 部署 Claude Code 与 inference-toolkit | 绿区 Linux arm64 / root 或有对应写权限 + `bash` | 工具安装、工作区、Claude 配置和持久化 Key；默认还会修改 hosts |

## 常用 AFD 流程

### 1. 宿主机创建容器

宿主机需安装 Git 和 Docker，镜像须提前 pull/load；脚本中的 NPU 设备和挂载路径必须适用于当前机器。下面选择自定义共享目录：

```bash
IMAGE='your-local-ascend-image:tag'
AFD_HOME_NAME=my_afd bash scripts/create_container.sh "$IMAGE" my-afd host --no-enter
```

工具随后位于 `/home/my_afd/shell-utils/`，是真实 Git 工作区。上例初始化完成后返回；后续通过`docker exec -it my-afd bash`进入该容器，可在工作目录使用下面的快捷入口，也可切换到工具根目录运行仓库命令。

所选工作目录还会自动生成三个可执行快捷入口：

```text
/home/my_afd/
├── afd_serve_A.sh
├── afd_serve_F.sh
├── aisbench_run.sh
├── create-container.sh
├── proxy.sh
└── shell-utils/
```

它们转发到 `shell-utils/scripts/` 中的同名脚本，保留参数、环境变量和当前工作目录；`git pull` 后直接使用更新版本，不必重新复制。已有同名文件内容不同时先备份，重复初始化相同入口不会产生额外备份。

容器内可直接在所选目录使用（F/A 仍需分别在两个终端运行）：

```bash
cd /home/my_afd
bash afd_serve_F.sh --enforce-eager
# 另一个终端，同一目录
bash afd_serve_A.sh --enforce-eager
# 等 Attention API 就绪后运行
bash aisbench_run.sh accuracy --port 18000
bash aisbench_run.sh perf --port 18000 --input-len 4096 --output-len 512
```

也支持 `./afd_serve_F.sh`、`./afd_serve_A.sh`、`./aisbench_run.sh`；原来的仓库内调用方式继续可用。

更新工具时，在该目录执行：

```bash
cd /home/my_afd/shell-utils
git status --short
git pull --ff-only
```

本地有修改时先检查 `git diff` 并自行合并或保存，不要用强制重置覆盖它们。已有无 `.git` 的旧副本不能直接 pull；使用更新后的容器脚本重新初始化即可按上述规则备份迁移，无需重建容器。迁移后请重新 `cd` 到工具目录。

桥接网络示例见容器脚本头部；宿主机的 `127.0.0.1` 隧道代理不能直接作为 bridge 容器的代理地址。初始代理通常在加载时隐藏提示输入密码。

### 2. 容器内预检与构建

```bash
cd /home/my_afd/shell-utils
export AFD_HOME_NAME=my_afd

# 单独诊断，不修复动态库
bash scripts/afd_preflight.sh --no-net

# 构建入口的预检：必要时也会尝试 SSL 隔离修复
bash scripts/afd_build_and_compile.sh --preflight-only

# 新容器首次完整构建；--force 会删除并重新 clone 对应源码，先保存本地改动
bash scripts/afd_build_and_compile.sh --force
```

vLLM-Ascend 安装前先复用精确 `triton-ascend==3.6.0+dev20261215`；缺少时要求提供匹配平台的可信 wheel URL 与真实大小，使用持久缓存续传、校验后本地安装。没有内置猜测的 dev wheel 地址，不沿用旧 `3.6.0.post2`。下载中断可重跑原命令，无须 `--force`；详见 [wheel 下载与恢复](docs/wheel_download.md)。

`--no-net` 只代表不做网络探测；完整构建仍可能需要网络。普通重复构建可不加 `--force`，但仅适用于确认已在当前容器完整安装过的环境。构建脚本不替你 source 代理；需要时先运行 `source scripts/proxy.sh`。

### 3. 两个终端依次启动 F 和 A

当前默认权重是 `/mnt/share/weight/DeepSeek-V4-Flash`，两端都可用 `MODEL_PATH`、`SERVED_MODEL_NAME` 覆盖。这里的默认配置不等同于 `docs/` 中历史 V4.1 实验配置。

```bash
# 终端1，同一容器的仓库根目录：先启动 FFN
bash scripts/afd_serve_F.sh

# 终端2，同一容器的仓库根目录：再启动 Attention
bash scripts/afd_serve_A.sh
```

| 开关 | 默认 | 另一种选择 |
| --- | --- | --- |
| 最大上下文 | `MAX_MODEL_LEN=18432`，18K tokens | 用 `MAX_MODEL_LEN` 显式覆盖 |
| gate 计算位置 | `GATE_ON_ATTENTION=false`，在 FFN | `true` 放到 Attention |
| 图 / eager | `ENFORCE_EAGER=0`，FULL_DECODE_ONLY | `--enforce-eager` 或 `ENFORCE_EAGER=1` |
| DBO | `DBO=0` | `DBO=1`；阈值 `DBO_DEC=32 DBO_PRE=512` |
| A2E 传输量化 | `QUANT_MODE=0`，BF16 | `QUANT_MODE=4`，MXFP8 |

两端使用匹配的模型、rank 数、connector 地址/端口及上述开关。MXFP8 选项只控制 connector 传输量化，不是模型权重量化，也不改变默认 `KV_CACHE_DTYPE=fp8`。

例如 eager + BF16 + gate 在 FFN：

```bash
# 在两个终端分别执行，仍然先 F 后 A
QUANT_MODE=0 GATE_ON_ATTENTION=false bash scripts/afd_serve_F.sh --enforce-eager
QUANT_MODE=0 GATE_ON_ATTENTION=false bash scripts/afd_serve_A.sh --enforce-eager
```

默认 Attention API 为 `127.0.0.1:18000`，FFN 为18010，connector 为6239。客户端请求只发 Attention；启动命令持续运行是正常现象，需等待 API 就绪后再评测。

### 4. 冒烟、精度和性能

```bash
# 接口冒烟
bash scripts/test_openai_api.sh 18000

# GSM8K 精度
bash scripts/aisbench_run.sh accuracy --port 18000

# 显式选择一组较小的性能负载
bash scripts/aisbench_run.sh perf --port 18000 \
  --input-len 4096 --output-len 512 --concurrency 32 --request-count 128
```

性能默认值是输入16384 / 输出1024 / 并发128 / 请求128；A/F 启动脚本默认 `MAX_MODEL_LEN=18432`（18K）。目标输入+输出为17408，剩余1024 tokens 用于额外开销；实际输入还受 tokenizer / chat template 影响，超出预算时应提高两端的 `MAX_MODEL_LEN`。

性能现在独立使用`vllm_api_stream_chat.py`（stream=True、ignore_eos=True），精度保留`vllm_api_general_chat.py`（stream=False、正常EOS）。perf在写配置前检查服务context；API未声明上限时需传已核实的`--context-limit`。正的TTFT/TPOT不单独证明流式，须保留真实SSE及服务归属证据。
多拓扑、三种负载及五档并发按[性能协议](docs/performance-protocol.md)和独立profile执行；不照抄启动脚本默认值。AFD与原生基线的prefix caching默认关闭，容量不足点标记排队/失败，不混作相同物理batch。

`aisbench_run.sh --prepare-only` 仍会发现服务、可能安装包、部署数据并改配置，只跳过正式测试。结果默认写到 `outputs/aisbench_<模式>_<时间>_<PID>/`，可用 `AISBENCH_WORK_DIR` 覆盖。一次共享安装上的评测配置会被改写，不要并行运行多个配置写入。

## 供 agent 检索与调用

1. 先从上表按任务选入口，并读取脚本头部，确认运行位置、前提、参数和写入范围。不要用“无参数批量执行所有脚本”来探测功能。
2. 诊断优先选择专用入口：`afd_preflight.sh --no-net` 检查本地依赖；`afd_ssl_fix.sh check/print` 检查或预览库修复；`discover_vllm_model.py` 发现服务。它们不替代 NPU 实际推理验证。
3. 自动化时显式指定目录、容器、模型、端口和执行模式，避免交互默认值；A/F服务在独立终端/进程启动，混部启动单项服务。创建容器使用`--no-enter`在初始化后返回，再分别核对容器与服务就绪。
4. 需要当前 shell 状态时 source `proxy.sh` / `detect_soc.sh` 并检查返回码；不要从另一个 Bash 子进程期待获得环境变量。
5. 读取 JSON/退出码确认结果，不只匹配“Complete/PASS”字样；接口冒烟的 PASS 不代表最终回答完整、精度或性能达标。代理解析成功也不等于认证转发成功。
6. 本仓库脚本会在所用环境中操作配置或包；`--force` 会重建源码，`--prepare-only` 会准备和修改评测配置。Key/代理密码通过既有交互或环境提供，不写进文档、提交或对外日志。

### 可解析输出与参数入口

| 需求 | 入口 / 结果 |
| --- | --- |
| 代理地址 | `bash scripts/resolve_proxy_ip.sh --quiet` → stdout `HOST:PORT`；0 成功，1 不可用，2 参数错误 |
| 模型发现 | `python3 scripts/discover_vllm_model.py --port 18000` → stdout JSON：`host/port/model_name/model_path/port_source/path_source`；0 成功，2 失败 |
| SSL 报告 | `bash scripts/afd_preflight.sh --json runs/preflight.json` → `network_checked/fails/warns/checks`；0 通过，2 扫描失败，3 参数错误 |
| 构建记录 | AFD 根目录的 `logs/afd_build_all.log`、`logs/afd_preflight.json` 和 `.build_stamps/` |
| 评测记录 | `AISBENCH_WORK_DIR` 或脚本打印的结果目录；其中保存 `service_info.json` |

支持 `--help` 的 Shell 入口：`afd_preflight.sh`、`afd_ssl_fix.sh`、`afd_serve_A.sh`、`afd_serve_F.sh`、`aisbench_run.sh`、`deploy_green_zone_agent.sh`、`install_gsm8k.sh`、`resolve_proxy_ip.sh`、`vllm_build_latest.sh`、`fetch_whl.sh`。Python 辅助工具 `discover_vllm_model.py` 也支持 `--help`。其他脚本的用法以文件头部为准。

## 回归测试

这些测试使用临时目录、模拟依赖和本地服务，不要求真实 NPU，但也不证明 Ascend 实机服务可运行：

```bash
python3 -m unittest discover -s tests -v

# Agent skill 静态验证（本地检查环境需 PyYAML）与门禁行为
python3 scripts/validate_agent_skills.py
python3 -m unittest discover -s tests -p 'test_agent_run.py' -v

# 只跑服务发现与 AISBench 测试
python3 -m unittest discover -s tests -p 'test_gsm8k_benchmark.py' -v
```

Windows 需安装 Git Bash，并将 `BASH_FOR_TEST` 指向其可执行文件，设置 `PYTHONUTF8=1`。每个测试文件顶部也有单独执行示例。

| 测试文件 | 覆盖范围 |
| --- | --- |
| [test_gsm8k_benchmark.py](tests/test_gsm8k_benchmark.py) | 模型发现、精度/性能配置、参数兼容 |
| [test_perf_protocol.py](tests/test_perf_protocol.py) | 矩阵/等卡数、配置恢复、SSE、原生结果解析、服务身份及失败重试；无NPU |
| [test_gsm8k_deploy.py](tests/test_gsm8k_deploy.py) | 数据包校验、部署与安装路径 |
| [test_fetch_wheel.py](tests/test_fetch_wheel.py) | wheel 截断/超时续传、缓存校验与构建安装顺序 |
| [test_agent_run.py](tests/test_agent_run.py) | 阶段依赖、精度门禁、profiler 污染、证据路径、冻结配置和结果记录 |
| [test_profiling.py](tests/test_profiling.py) | 采集环境与无副作用预览、启动参数/退出码、离线解析和缺失产物检查；不执行 NPU |
| [test_preflight.py](tests/test_preflight.py) | SSL 扫描和构建前检查 |
| [test_proxy.py](tests/test_proxy.py) | 代理解析、探测和容器初始化 |
| [test_shell_utils_deploy.py](tests/test_shell_utils_deploy.py) | 真实 Git 部署、旧目录备份迁移、凭据保留、pull 与失败恢复 |
| [test_soc.py](tests/test_soc.py) | SOC 探测、导出与 stamp |
| [test_ssl_fix.py](tests/test_ssl_fix.py) | 库隔离修复、镜像供体与撤销 |

## 详细文档

- [专题文档目录](docs/README.md)
- [代理自动解析与配置](docs/proxy.md)
- [SSL 扫描与隔离修复](docs/afd_preflight.md)
- [Triton wheel 下载中断与续传](docs/wheel_download.md)
- [AISBench、GSM8K 与服务发现](docs/gsm8k.md)
- [上游最新栈构建](docs/vllm_build_latest.md)
- [AFD 性能运行手册](docs/afd_deepseek_v4_perf_green_runbook.md)
- [流式性能比较协议与矩阵执行](docs/performance-protocol.md)
- [AFD / 原生 vLLM Profiling 采集与离线解析](docs/profiling.md)
- [DeepSeek-V4.1 验证指南](docs/DEEPSEEK_V41_AFD_TEST_GUIDE.md)
- [DeepSeek-V4.1 交接说明](docs/DEEPSEEK_V41_HANDOFF_TO_QINGYUAN.md)
- [绿区 Agent 部署说明](docs/green_zone_agent_serve_guide.md)

专题文档可能记录特定机器、镜像或历史实验参数；实际调用以当前脚本和服务打印的配置为准。
