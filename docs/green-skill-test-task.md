# 绿区任务：实跑验证 shell-utils 七个 Skill

请在本次指定的绿区测试机上，使用[Pingzii/shell-utils](https://github.com/Pingzii/shell-utils)完成一次从容器到profiling分析的闭环，验证说明书、skill和脚本是否一致。请实际执行并返回证据，不只给计划。沿用本次已有授权，设备、容器和目录范围按实际分配核对。

本次选择 **DeepSeek-V4-Flash** 场景，不使用V4.1权重、启动配方或专属开关。模型选择属于本任务，不写回通用skill。已有工作树先看HEAD和本地修改，再按授权更新；禁止reset覆盖现场改动。记录最终使用的shell-utils SHA。

## 范围与固定实验

主闭环使用AFD **4A4F**，然后运行等卡数的**8卡原生混部**。先验收这两个小范围部署，不默认启动完整270-run矩阵，也不先跑128K/BS512重负载。

| 项 | 本次配置 |
| --- | --- |
| 模型、版本与容器 | 读取并核对现场实际值，保存私有profile；两种部署使用相同checkpoint和推理栈 |
| AFD设备 | Attention 0–3、FFN 4–7，DP4/DP4、TP1；若实际分配不同，按新分配显式修改profile |
| 原生混部 | 同一组8个设备，DP8/TP1、EP开启，使用原生ascend插件 |
| 功能配置 | gate-on-FFN、AFD传输quant_mode=0、DBO off、prefix caching关闭 |
| 执行与调度 | Graph FULL_DECODE_ONLY；context候选20480、每DP max_num_seqs=256、MBT=3072，其余参数取选定profile并核对支持范围 |
| 正式性能 | 16384输入 / 1024输出、全局并发128、每轮512请求、3次正式重复；profiler关闭 |
| 精度 | GSM8K全量1319题，general_chat、输出预算2048、正常EOS；本任务最低90% |
| Profiling负载 | 独立于正式性能；先尝试8192输入 / 128输出、并发1，按实际step和窗口调整采集计划 |

“BS128”是客户端全局并发，不等于每张卡的物理batch或max_num_seqs。context需容纳实际输入加输出，先确认权重装载和KV容量；不能把模板预算当成设备通过结论。

执行顺序：任务0→1→2；AFD执行任务3→4→5，再切换原生混部重复任务3→4→5，最后执行任务6及清理报告。以下按skill分工列任务，不要求同时保持两种部署占用同一组设备。

## 续跑：AFD已完成P0–P6、混部尚未测时

当前优先补齐**8卡混部P3–P6和成对表格**，profiling后置。保留已有AFD账本、三轮原始结果及配置，不重建容器或重新编译已验收推理栈。先导出AFD-only summary到新目录，最终两臂完成后再生成新的成对summary；单侧comparison没有混部数据不代表结构上不存在8卡基线。

- 冻结同一模型/checkpoint、vLLM/vLLM-Ascend/afd-plugin的实际源码、dirty diff/补丁hash及加载路径。dirty文件数量不等于相同构建；补齐AFD三轮各自TPOT/TTFT/E2EL原生字段，不能只保留第一轮p50。
- 先核对既有ss修复：容器内command -v ss及ss -ltnpH必须成功。已获准补装运行/诊断必要的缺失包，按容器发行版安装并记录包名/版本/命令与结果；RPM系ss来自iproute，Debian系来自iproute2。仅补工具且推理/评测代码未变时可沿用AFD基线；若安装实际改变核心推理或评测依赖，记录新身份并重新取得匹配的两臂数据。
- 源不可用时先查问题库的离线/兼容工具办法，不能以跳过PID/端口归属检查代替修复。宿主二进制复用须确认依赖与ABI，现场有效的拷贝不自动成为所有容器通用方案。
- **从AFD已测的同一份profile显式生成混部环境。** mix_serve.sh裸跑默认4卡，其默认context、max_num_seqs和图桶也不能代替本次AFD实值。先serve --print，确认8卡、DP8/TP1/EP、原生ascend插件及无AFD additional-config；逐项对照实际context、调度上限、MBT、图模式/桶、block/KV/indexer配置、缓存及profiler状态。对齐的是口径，吞吐不要求相等。
- 温和停本次A/F进程并确认端口/设备释放，启动混部；依次核对models、真实chat、SSE、当前PID/监听归属、实际decode Graph执行证据，再取得适用的P5精度依据。
- 两侧都核对请求期间的decode Graph执行，capture完成不替代replay证据；缺证据先查日志/可用统计并标未知，发现某一路回退则不能标为同Graph的有效对照。仅有KV GiB而无token容量时继续记UNKNOWN，不从内存字节数硬算驻留序列。
- 使用同一16K/1K、全局BS128、512请求，独立热身128请求后正式3次；stream_chat、stream=True、ignore_eos=True、request_rate=0、输出1024，核对零失败及实际长度。若吞吐差异很大，先复核单位、计时范围、实际长度/并发、Graph是否执行和服务归属，再保留真实差异，不调参追平。
- 两臂完成后，按[正式任务的回传字段](afd-vs-mixed-performance-task.md)交付runs.csv、points.csv、configs.json和failures.csv。本次小闭环是6条正式重复、2个参数点，标明不是270-run完整矩阵；保留旧失败attempt与依赖修复证据。绿区回传表格，蓝区绘图和比较。

## 任务0：afd-e2e——阅读、计划与记录

- 从README的性能入口、docs/README.md任务导航进入，读取七个skill所需内容、公共运行契约及选定场景。遇错再查knowledge-base，不一次执行所有已登记脚本。
- 执行`python3 scripts/validate_agent_skills.py`，核对索引/引用；这只代表静态检查。
- 区分两类JSON：`agent_run.py`使用完整阶段配置；`perf_matrix.py`使用性能profile。AFD和原生部署分别建阶段记录，性能对照共用同一份profile和独立实验root。
- 性能profile仅保留`afd-4a4f`、`mix-8`和`16k_1k`，batch_sizes=[128]、repetitions=3、request_multiplier=4。计划应恰好6个正式run；profile文件放configs目录，不能预先占用要求为空的性能实验root。
- 另做三项**只读**单点计划/启动预览：4A2F/16K/1K/BS128、4A2F/128K/1K/BS512、8卡混部/128K/1K/BS512。每份单点profile只留该点，确认3个重复及正确设备/rank/context，不在这一步启动模型。
- 确定新的总产物目录，分开保存configs、AFD/原生阶段账本、performance、profiling、logs和最终report。阶段只按证据记录passed/failed/blocked；未请求的工具在报告注明未请求。

## 任务1：afd-container——容器与资源

- 检查分配设备、已有进程、端口、镜像、挂载、/dev/shm及实际SOC。不能为了本测试停止他人服务。
- 在授权范围内以全新名称/目录创建专用容器，自动化使用`--no-enter`；核对返回、容器真实状态和初始化结果。需要复用时记录reused及现场证据，不冒充新建通过。
- 核对工具目录是完整Git checkout，辅助脚本、skill、场景、问题库与数据均可见；代理/凭据不写日志。
- host-UVA等有设备副作用的诊断仅在所选场景确实需要时执行，不把脚本索引当作逐项执行清单。
- 输出：容器ID/image digest、资源与挂载、初始化日志、实际工具版本及本阶段结论。

## 任务2：afd-build——安装/构建与真实能力

- 核对镜像已有包及其import路径，读取构建脚本的实际pin和副作用；版本匹配时可按skill复用。需要新构建时只操作本次专用构建目录，遵守当前授权，保留首次失败和修复diff。
- 不虚构构建脚本支持的ref/SHA覆盖；目标与固定pin不符时记录差异及采用的处理方式。证书策略和源码清理按已有授权处理，不私自扩大范围。
- 检查三仓SHA/dirty diff、CANN/torch ABI、实际算子加载、SOC对应kernel和API库；只有文件或stamp不算通过。
- 输出：实际构建身份、加载/算子证据、日志、补丁及复用或新建的明确结论。

## 任务3：afd-serve——AFD和原生服务

- 先运行AFD，在两个持久终端先F后A，不等待F完整建组才启A。核对4/4 rank、设备、端口、模型及两端配置；保存准确PID/starttime/命令指纹和角色日志。
- API Ready后执行真实chat及SSE probe，检查非空最终回答、worker存活和当前API归属。单次/v1/models 200不能代替生成验收。
- AFD精度/性能完成后，温和停止本次拥有的A/F进程，确认端口和资源释放，再以mix_serve.sh启动原生8卡服务。
- 核对原生服务加载Ascend原生插件集合（含模型注册）、不加载afd，无AFD additional-config/connector；它是单个完整模型服务，可能包含多个OS进程。输入/输出和AISBench接口与AFD保持同一口径。
- 输出：两种部署各自的启动命令、实际生效配置、PID/日志、真实请求与服务证据JSON。精度/热身等字段必须依据实际结果填写，不先把示例布尔值全设true。

## 任务4：afd-accuracy——精度与API隔离

- 对两种部署分别取得适用的精度依据；复用记录必须匹配checkpoint/构建和实际配置，否则运行本任务的全量GSM8K。
- 使用`aisbench_run.sh accuracy`及`vllm_api_general_chat.py`，检查stream=False、ignore_eos=False、max_out_len=2048；确认样本量、截断情况及评分。
- 保存评分、样本数、请求异常、生效配置和日志。报告AFD与原生各自分数和pp差值，不额外猜测默认下降容差。
- 未达到90%或证据不完整时停止对应正式性能验收，保留结果并定位问题；不能改标签绕过门禁。

## 任务5：afd-performance——重点检查参数是否真的写对

- profiler-off。预先声明一轮同负载/并发的独立热身（128请求），热身日志单存；正式每轮512请求，不能事后把慢轮改称热身。
- 准备配置后检查实际安装位置与diff：perf修改`vllm_api_stream_chat.py`，batch_size=128、max_out_len=1024、stream=True、request_rate=0、ignore_eos=True；保留原模型类型/imports和其他约定生成参数。
- synthetic_config.py的Input MinValue=MaxValue=16384、Output MinValue=MaxValue=1024、RequestCount=512。核对CLI为stream_chat注册名，general_chat的精度预算没有被覆盖。
- 按当前AISBench版本确认原生CSV时延单位，再填服务证据；不能直接把示例中的s当实测单位。核对SSE、当前PID/端口和本轮POST日志。
- 使用同一性能profile/实验root，分别选择两个deployment完成3次正式重复；有条件按repeat交错部署顺序，记录实际顺序。每个部署/负载都使用其当前服务证据。
- 检查请求完整成功、实际OutputTokens达到1024、实际输入加输出未超context。保存每轮total/output token/s、TTFT、TPOT mean/p50/p90、实际长度、HBM及容量/排队标记。
- 执行summary，报告原始轮次、吞吐中位及范围、同BS/等8卡的吞吐和TPOT对比；保留失败点，不填零。
- 验证`--resume`会跳过已通过点。另在独立输出位置做一次“显式context-limit小于名义ISL+OSL”的负例，确认在写配置前拒绝；保留退出码和配置未变化的证据，不故意制造设备OOM。
- 检查矩阵结束后共享配置按指纹恢复；直接调用wrapper仅保留备份，不要混淆两种行为。

## 任务6：afd-profiling——采集、解析、分析必须分开验收

先保存profiler-off结果，再建立独立采集目录/服务身份。先验收AFD的双角色采集；完成后再验收原生vLLM的HTTP采集。两套profiler不在同一worker同时开启。

**AFD采集：**读取docs/profiling.md，使用场景中的A/F启动脚本，经afd_prof_run.sh显式传`--serve-script`启动，两个终端共用run名和绝对输出根目录。注意perf_matrix.py serve为正式性能主动关闭AFD profiler，不能直接拿它作为本阶段的采集启动方式；按profile核对并传入原始角色脚本所需环境。

schedule是runner step而非请求数。先核对初始化/capture消耗，检查trace确实覆盖API Ready后本次请求的目标prefill/decode；只采到初始化不能通过。不要将默认schedule或旧stream编号视为适用于当前版本。

**原生采集：**在本轮专用启动脚本的真实vllm serve命令中加官方支持的`--profiler-config`，保留原8卡并行及其他配置；就绪后POST `/start_profile`、发送短负载、POST `/stop_profile`。mix_serve.sh不支持任意额外CLI透传，不能直接在脚本末尾追加该参数；生成专用启动命令时保留实际仓库辅助脚本路径，记录与已验收启动配置的diff。

**解析：**正常停止采集服务并确认flush后，在匹配torch_npu的容器运行parse_profiles.py。AFD用run布局并要求非空trace_view.json、kernel_details.csv；原生按实际目录使用traces布局。核对每个rank/PID/设备，不能只数目录。4A4F每侧4个rank、原生8个rank；期望trace数量还取决于实际输出规则，须确认唯一性。

**分析：**每个rank独立选择有证据的稳定窗口，用summarize_profile.py保留shape/dtype/core、count/p50/p90、时间区间与来源hash/行号。区分prefill/decode、初始化及capture；跨设备比较先核对时钟依据。生成统计文件后补完Observed、Hypothesis、Unknown和Next measurement，不把top算子排名当成根因。profiling负载与正式性能不同，不能直接定量换算收益。

**输出：**采集计划与请求日志、原始trace/CSV、rank映射、解析summary、逐rank统计和最终analysis.md。分别报告“采集通过 / 解析通过 / 分析完成”，profiler-on吞吐不进入正式性能表。

## 发现问题和最终交付

遇错先保存首次错误、版本、命令和配置，再检索问题库。分清说明书错误、脚本缺陷、环境依赖或运行时支持缺口；按当前授权在专用分支/副本作最小修复并复验，保留diff。构建或有效源码变化后使用新的运行身份，旧产物不改称新版本实测。

新问题按knowledge-base模板记录并更新索引；修复失效则更新原条目的适用范围。无法在当前范围闭环时给出blocked、证据和具体改进项，不靠绕过检查使所有阶段变绿。

最终交付一份report.md：

- 七个skill分别的fresh/reused、pass/fail/blocked、首次问题、处理和复测结论，附产物路径。
- 完整构建/模型/容器身份，AFD和原生精度、原始性能轮次及对比，profiling采集/解析/分析结果。
- 哪些参数/文件被实际修改，哪些说明与代码不一致，需要回传维护的diff和问题库条目。
- 服务退出与清理分别记录；只处理本次拥有的进程，核对资源/端口，无关服务不动。强制清理不能冒充正常退出。

本任务的成功标准是：按说明完成可复核闭环，或准确暴露并留存阻塞与缺陷；不要求证明AFD一定比混部快。
