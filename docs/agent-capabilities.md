# Shell Utils → Agent Skill 能力映射

盘点基线：`d6fec2d`（2026-12-10）。检查了 README、全部18个原有 scripts、docs 索引及相关专题、8个原有测试模块；没有原有 SKILL.md。命令实际语法优先于历史手册。
以下是可复用工具及真实限制，不代表本次做过容器或 NPU 验证。

遇错时使用独立的[问题库](../knowledge-base/README.md)检索报错、版本条件、诊断和复验方法。它是按需读取的文件索引，不是自动修复执行器；新的设备结果按模板更新，不加入skill故障清单。

| 阶段 | 实际脚本 / 参数或调用方式 | 已有能力与输出 | 副作用 / 退出约定 / Gap | Skill |
| --- | --- | --- | --- | --- |
| P0/P1 | `scripts/create_container.sh IMAGE NAME host --no-enter` 或 `port HOST:CONTAINER...` | 部署工具、创建/启动容器、初始化后返回；有TTY时可选交互 | 固定8卡/privileged/2g shm、挂载宿主库；无安全 dry run/资源锁 | afd-container |
| P0/P1 | `source scripts/proxy.sh` | 代理、Git/pip/CMake 配置 | TLS 默认关闭，支持 PROXY_INSECURE_SSL=0；可保存交互凭据，需禁回显 | afd-container/build |
| P0/P1 | `scripts/resolve_proxy_ip.sh --no-cache --deadline 10` | HOST:PORT 地址与探测 | 默认可写缓存；0成功/1不可用/2参数错误 | afd-container |
| P1/P2 | `source scripts/detect_soc.sh` | 实际 SOC，当前 shell export | 设备不可见/无法识别就失败；蓝区不运行真实导入 | afd-container/build |
| P1/P3按需 | `ASCEND_RT_VISIBLE_DEVICES=已分配空闲卡 python3 scripts/check_host_uva.py` | 核对设备核读取注册宿主内存，返回HOST_UVA_OK/BROKEN | 会分配NPU张量、注册共享内存并运行kernel；仅用于依赖该能力的场景，故障见KB-022 | afd-container |
| 可选 | `scripts/init_container_ssh.sh`（读头部，无通用 CLI） | 配置 sshd | 改root登录、密码/包/密钥；不是 E2E 必需，不自动调用 | afd-container |
| 可选 | `scripts/update_container_bashrc.sh` | 别名、部署 GSM8K | 改用户 .bashrc/数据；不替代验收 | afd-container |
| P2 | `scripts/afd_preflight.sh --json PATH [--no-net] [--timeout N] [-c NAME]` | SSL/库/网络 JSON | 0/2/3；内部始终关闭 Git/CMake TLS，无保留验证开关；-c 输出在容器内 | afd-build |
| P2 | `scripts/afd_ssl_fix.sh check/print/apply/revert --state-dir DIR` | 诊断、独立 wrapper/env.sh | apply写状态，宿主模式可启动供体；错误可到4 | afd-build/container |
| P2 | `scripts/fetch_whl.sh URL OUTPUT EXPECTED_BYTES [SHA256]` | .part续传、大小/CRC/METADATA | 默认insecure，须显式PROXY_INSECURE_SSL=0；下载不安装 | afd-build |
| P2 | `scripts/afd_build_and_compile.sh [--force] [--preflight-only]` | [0.36固定目标](afd_build_target.md)、torch精确版本检查、Triton dev复用/显式源续传、三仓构建与stamp | pin写死；默认AFD取上游main；force删源码；隐式TLS关闭/SSL修复；缺部分产物只WARN；未做本轮设备构建验收 | afd-build |
| P2历史 | `scripts/apply_ascend_patches.py REPO --manifest FILE` | 旧0.34 backport的基线/hash校验、幂等应用及上游修复识别 | 当前0.36默认构建已包含SAS修复，不调用旧补丁；历史清单和设备证据不改写 | afd-build |
| 对照 | `scripts/vllm_build_latest.sh` / `--help` | 上游main对照构建 | 不装afd-plugin；替换当前Python包；应单独环境 | afd-build |
| P3 | `scripts/afd_serve_F.sh [--enforce-eager]` | 已有场景的FFN前台启动器 | exec退出码透传；模型/拓扑专用，须由场景显式选择；无受管停服 | afd-serve |
| P3 | `scripts/afd_serve_A.sh [--enforce-eager]` | 已有场景的Attention前台启动器 | 同上；无readiness JSON；切换目标需核对脚本支持范围 | afd-serve |
| P4/P5/P6 | `python3 scripts/discover_vllm_model.py --host H --port P --model M --model-path DIR` | stdout JSON模型/路径来源 | 0/2；远程API不能推导本机权重路径 | afd-serve/accuracy/performance |
| P4 | `scripts/test_openai_api.sh PORT [MODEL] [PROMPT]` | models/chat、usage/finish_reason | max_tokens固定512、stream=false；reasoning-only可PASS | afd-serve |
| P5 | `scripts/install_gsm8k.sh --required --package-dir DIR` | hash/行数校验、安装数据 | 写数据并备份不同旧数据；--required使无包硬失败 | afd-accuracy |
| P5/P6 | `scripts/aisbench_run.sh accuracy/perf --port P ...` | accuracy用general_chat；perf用stream_chat；服务发现、配置/元数据快照和context检查 | 可装包/改共享配置/.bashrc；prepare-only仍写；精度评分按实际后端解析 | afd-accuracy/performance |
| P3/P6对照 | `scripts/perf_matrix.py plan/serve/run/summary`、`scripts/mix_serve.sh` | 场景驱动的AFD/原生混部、串行扫点、重复/续跑、等卡数摘要；本地服务PID/配置和POST核对 | 限定TP1/均匀EP协议；run依赖容器内ss可执行；不管理容器/设备预约/模型停服；需要已有精度及热身证据 | afd-serve/performance |
| P6 | `scripts/check_stream.py`、`scripts/read_aisbench_perf.py` | 同服务SSE probe；原生CSV/common JSON配对解析并显式转换时延单位 | probe的chunk不等于token；版本/格式不符停止；设备实跑待验证 | afd-performance |
| 可选 | `scripts/deploy_green_zone_agent.sh --help` | 安装Agent/toolkit | 可写Key/hosts/包；不自动执行 | 不自动调用 |
| P7 | `scripts/prof_env_attn.sh` / `prof_env_ffn.sh`（source） | 导出角色schedule和trace目录 | 共用prof_env.sh，不创建目录；须在启动shell里source | afd-profiling |
| P7 | `scripts/afd_prof_run.sh attn/ffn RUN --serve-script FILE [--print]` | 单角色采集启动，显式选择场景启动器 | --print无写入；缺脚本参数报错；实跑占用设备，拒绝复用已有角色输出目录；不替用户停服 | afd-profiling |
| P7 | `scripts/parse_profiles.py ROOT --layout run --expected-traces-per-side N` | 延迟加载torch_npu，检查/补充analyse产物和数量，stderr逐trace进度 | --check-only不导入NPU；缺文件/空产物/数量失配非零；只验证文件和计数，不证明rank覆盖/根因 | afd-profiling |
| P7 | `scripts/summarize_profile.py CSV --window START END` 或 `--step ID`，配合 `--output DIR` | 逐rank分布、shape/dtype/core分组、时间并集、来源行号/hash及两组对照 | 标准库离线；step只用实际本地标签，不补缺失字段，不校时/判断根因；coverage不是设备利用率 | afd-profiling |
| P7原生 | vLLM启动的 `--profiler-config` + `/start_profile`、`/stop_profile` | HTTP窗口控制 | 不是AFD step schedule；不能假设覆盖外部FFN；见profiling指南 | afd-profiling |
| P0–P8 | 新增 `scripts/agent_run.py` | 阶段依赖、精度/性能门禁、attempt记录、报告 | 只记账，不执行远程任务、不验证证据真实性、不替代授权 | 全部 |

## 待建设 Gap

1. **TLS-safe build/preflight**：增加保留证书校验的开关；当前无例外授权就阻塞该脚本路径。
2. **可配置 pin 与可靠复用**：任意branch/SHA、安装环境fingerprint、重装但不删源码；不能用同名环境变量覆盖写死版本。
3. **受管生命周期与资源隔离**：owner-aware start/readiness/stop、设备预约、可配置挂载；当前依赖harness进程能力或人工终端。
4. **API最终回答与输出预算**：当前smoke只提供基础连通性；P4需核对响应或用已安装客户端补请求。
5. **AISBench版本适配/解析**：已有stream性能配置和一种原生CSV/JSON解析器；其他版本格式、ITL及精度评分仍须现场确认，子集/few-shot无wrapper参数。
6. **场景适配**：通用阶段仍由Agent读取场景后编排；新增性能矩阵profile执行器只覆盖其声明的协议，不是所有模型/拓扑的自动注册器。模型专属逻辑留在场景层，配置存在不等于运行时适配完成。
7. **Profiler多版本与归因**：已有AFD环境/启动封装、离线解析和kernel汇总对照，原生vLLM按官方参数/API控制；rank唯一性、采集窗口有效性、跨设备时钟与自动根因分析仍须核实，不能从文件数量或汇总排名推断。

Gap处理：使用已验证替代路径并记录来源，或停止相关阶段并提出改进。不得为全绿伪造记录。
