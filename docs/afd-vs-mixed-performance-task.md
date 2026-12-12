# 绿区任务：AFD与原生混部的性能区间对比

请在本次指定的测试机和已分配设备上，使用shell-utils实际完成下述性能矩阵，回答两个问题：

1. 相同输入/输出负载下，AFD和原生混部分别在哪些全局BS点占优，优势区间如何随AFD拓扑变化？
2. 相同负载、相同BS、相同总卡数时，两者的吞吐和TPOT分别相差多少？

本任务是正式性能实验，与[整套skill实跑验收](green-skill-test-task.md)分开。**绿区负责实际测量、核验和回传结构化表格；蓝区负责画图、优势区间及交叉位置分析。绿区不承担绘图任务。** 优先复用已验收容器/构建，核对实际身份；不为跑矩阵默认重建环境。先读README性能入口、afd-serve/afd-accuracy/afd-performance及[性能协议](performance-protocol.md)，遇错按问题库处理。请实际执行并按下文交付数据，不只返回计划、截图或绿区目录路径。

## 一、实验矩阵与配对

本次选择DeepSeek-V4-Flash，使用同一checkpoint和推理栈。模型参数属于本任务的场景，不写进通用skill。

| 维度 | 取值 |
| --- | --- |
| 输入/输出tokens | 8192/1024、16384/1024、131072/1024 |
| AFD拓扑 | 2A2F、4A2F、6A2F、4A4F |
| 原生混部 | 4卡、8卡，TP1、EP开启 |
| 客户端全局BS | 32、64、128、256、512 |
| 每点正式重复 | 3次 |
| 每轮请求数 | 4×BS，即128、256、512、1024、2048 |

完整计划为6种部署×3种负载×5个BS=90个参数点，3次重复共270个正式run，热身另计。这是计划规模，不预先假设所有点都能部署或跑完。

等卡数比较：2A2F对4卡混部；6A2F和4A4F分别对同一组8卡混部。当前256专家、TP1、均匀EP协议不包含6卡混部，因此4A2F仍回传全部BS的数据及卡数，供蓝区单独展示；跨卡数比较须标明资源差异。这不代表所有模型或EP实现都永久不支持6卡。

## 二、固定条件与执行准备

- 从[性能profile模板](../scenarios/deepseek-v4-flash-perf.example.json)生成私有配置，填写实际模型路径、served name、容器、框架/算子/AISBench版本与补丁。启动和评测共用该配置，不复制另一模型的路径或历史参数。
- 首轮固定：AFD为gate-on-FFN、quant_mode=0；两类部署都使用DBO off、Graph FULL_DECODE_ONLY、prefix caching关闭。模型权重量化、KV策略、block size、图桶和调度参数保持选定profile的统一约定。quant_mode=0仅指AFD传输，不意味着权重/KV都是BF16。
- 每DP max_num_seqs和客户端BS分开，保持本轮服务端调度策略固定。拓扑改变会改变DP数量和总驻留能力，记录running/waiting、KV容量及抢占，不能把全局BS当作每rank物理decode batch。
- 每种负载按profile使用对应context，核对checkpoint支持及实际token总数；--context-limit不能扩大已运行服务的限制。长输入先做真实长度冒烟。
- 在同一组设备上顺序运行部署，记录设备映射与实际顺序；只温和停止本次拥有的进程。版本、权重或有效构建变化时另建实验身份，不将改前改后数据塞进同一基线。
- 正式性能前，每种部署须有适用的精度依据。需要新跑时用general_chat、GSM8K全量1319、输出预算2048，最低90%；记录两类部署的评分，未通过者停止正式性能验收。

## 三、工具怎么用及怎么检查配置

先执行`perf_matrix.py plan`和`serve --print`，核对完整矩阵及每个部署的实际启动参数。AFD先F后A；原生用mix_serve.sh，加载Ascend原生插件集合（含模型注册），不加载afd、不附加AFD connector。

| 配置 | 本轮必须实际生效 |
| --- | --- |
| vllm_api_stream_chat.py | batch_size=当前BS、max_out_len=1024、stream=True、request_rate=0、generation_kwargs.ignore_eos=True；地址/模型名对应本轮服务 |
| synthetic_config.py | Input MinValue=MaxValue=当前ISL；Output MinValue=MaxValue=1024；RequestCount=4×BS |
| vllm_api_general_chat.py | 用于精度、stream=False、正常EOS、独立输出预算；不被性能改写 |
| 服务启动器 | A/F或混部设备、DP/TP/EP、context及缓存实际值与profile一致；profiler关闭 |

用aisbench_run.sh perf自动定位安装目录并修改配置；保留各自模型类型/imports，核对最终CLI的--models确为stream_chat注册名。不要只改文件名后仍发非流式请求，不虚构wrapper没有的--stream或--num-prompts开关。

正式前核对同服务SSE及内容chunk的实际到达，保存PID/starttime/命令指纹、API监听归属与当前日志。按安装版本确认原生CSV时延单位，不能凭正TTFT/TPOT或模板里的单位声明直接通过。每轮检查实际成功数、OutputTokens及输入加输出总长度。

阶段账本和性能profile是两类格式。整个矩阵使用同一份冻结profile和新的空性能root；各部署的服务证据随实际PID更新，不能把旧服务证据沿用到重启后的服务。配置文件和启动日志放性能root之外的本次目录，避免预占要求为空的root。

## 四、测量顺序、热身与重复

1. 先以16K/1K、BS128跑通4A4F和8卡混部的一次完整压测链路，核对配置、长度、流式指标、原生报告与解析。使用独立单点profile/root，结果只作预检，不计入正式270个run；通过后再以完整冻结profile测矩阵。
2. 每种新拓扑先验证权重能装载；每种新context先验证真实长度与KV条件。部署或模型前置条件失败时记录blocked及原因，不把整组未执行点写成实测失败或零吞吐。
3. 每次启动部署/切换负载后，对本轮可运行的BS各预先运行一轮BS个请求作热身，结果单存、明确不计入正式3次。某点热身失败按第五节处理，不丢弃其他可行点。当前工具没有内置逐点热身hook，需Agent显式执行并记录，不宣称它自动完成了热身。
4. 按重复轮次交错部署顺序。4卡组可按“混部→2A2F、2A2F→混部、混部→2A2F”；8卡组三轮采用“混部→6A2F→4A4F、6A2F→4A4F→混部、4A4F→混部→6A2F”。4A2F独立重复，记录其测量时间。
5. 使用run的--repeat选择一轮，内部扫描profile中的5个BS。同一冻结root按--resume继续，已通过点跳过，失败attempt保留。

示例命令，变量均先设为本次真实路径和当前服务证据；原生选择mix-4或mix-8并提供自己的证据：

```bash
python3 scripts/perf_matrix.py plan --profile "$PROFILE"

python3 scripts/perf_matrix.py run --profile "$PROFILE" \
  --deployment afd-4a4f --workload 16k_1k --repeat 1 \
  --service-evidence "$SERVICE_EVIDENCE" --root "$EXPERIMENT_ROOT" --resume

python3 scripts/perf_matrix.py summary --root "$EXPERIMENT_ROOT" --output "$NEW_REPORT_DIR"
```

注意：仅传deployment/workload仍会扫描全部profile BS。最初单点预检使用独立单点profile/root，完整矩阵重新测该点；不能改已冻结profile，也不能把预检数据再计作额外独立重复。

## 五、容量与失败点

记录每独立DP副本KV token容量，按实际ISL+OSL估算驻留数；缺证据则UNKNOWN。超估计容量的点标QUEUED_ESTIMATE，保留其用户侧吞吐/TPOT含义，不解释为相同物理batch的纯算子对比。

OOM、超时、失败请求和配置错误分别记录。run在失败时停止当前部署/负载子矩阵；不能声称它会自动跳过故障继续全部BS。先保存首次错误、检查服务健康，再按问题库及本次授权修复/复测，避免对同一容量失败无限resume。
其他可行部署/负载可以继续。需要筛选可运行BS时另建profile/root，保留与主矩阵的关联；未实际测的点保留not_run/blocked原因，不能静默删点、降输入/输出或换权重后继续称同一实验。

## 六、绿区汇总的口径

- 性能表同时保留output token/s和total token/s，两者不混用；每轮TTFT/TPOT/E2EL统一回传毫秒，并记录原生报告的单位及转换依据。
- 逐点汇总仅使用成功且验收有效的正式重复。吞吐取重复中位数并保留min/max；TPOT主值取“各轮TPOT均值的中位数”，保留min/max。每轮请求级p50/p90另外保留，不能将三个p90求平均后称作全体请求p90。
- 保留3个正式重复的逐轮数据，不能只回中位数、最好一轮、最佳BS或峰值。热身不计入正式表，失败重试不重复计作新的独立repeat。
- 重复不足时保留实际数量和incomplete状态；失败/阻塞/未测保留行和原因，指标未知留空，不填零，也不根据相邻BS插值补齐。
- 可保留工具生成的summary.csv、comparison.json，但最终必须带回下文完整字段。当前summary.csv并不包含全部版本、成功数、实际长度边界、E2EL和时间字段；需从case.json、冻结profile、服务证据及原生CSV/JSON补齐导出，不能声称现有summary自动包含所有字段。

## 七、必须带回蓝区的表格与配置

回传包至少包含以下文件。性能数据用UTF-8 CSV，数字不带千分位或单位后缀，不提前舍入成整数；缺失值留空并有状态/原因。单元格中的错误摘要保持单行，完整日志在绿区留存。

| 文件 | 粒度与用途 |
| --- | --- |
| `runs.csv` | 每个计划的“部署×负载×BS×repeat”一行，记录所选实际attempt；完整主矩阵应有270行，包含未完成状态。这是蓝区复核波动与重算统计的基础。 |
| `points.csv` | 每个“部署×负载×BS”一行，主矩阵90行，包含有效重复数、统计值和完整性状态；用于蓝区按BS画线。 |
| `configs.json` | 实际版本、模型/配置、调度与计时口径，以及CSV行数/单位/关联信息；不能只给配置文件在绿区的路径。 |
| `failures.csv` | 实际失败attempt、阻塞原因和说明书/脚本问题清单；保留此前失败后重试成功的记录。没有问题时也返回表头并说明0行。 |

### runs.csv必需字段

| 字段组 | 列名 |
| --- | --- |
| 身份与计划 | `experiment_id, config_id, workload_id, deployment_id, kind, total_cards, input_len_requested, output_len_requested, batch_size, repeat, attempt, status` |
| 请求计数 | `planned_request_count, request_count, success_requests, failed_requests`，分别表示计划与原生报告实际值 |
| 实际长度 | `input_tokens_mean, input_tokens_min, input_tokens_max, output_tokens_mean, output_tokens_min, output_tokens_max` |
| 性能，吞吐token/s、时延ms | `output_token_throughput, total_token_throughput, ttft_mean_ms, tpot_mean_ms, tpot_p50_ms, tpot_p90_ms, e2el_mean_ms` |
| 时序与质量 | `started_at, finished_at, capacity_label, error, evidence_id`；时间含时区，容量可为UNKNOWN/QUEUED_ESTIMATE/WITHIN_ESTIMATE |

kind使用afd/mix，BS是全局并发。status区分passed/failed/interrupted/blocked/not_run，不能把未发请求的点伪装成成功。同一实验内以`deployment_id + workload_id + batch_size + repeat`唯一定位一行，重试只保留选定attempt进入本表，旧失败保留在failures.csv及原始产物中。若多root补测或有效构建变化，用不同experiment_id并保留关联，不能直接混成同一批重复。

### points.csv必需字段

| 字段组 | 列名 |
| --- | --- |
| 分组身份 | `experiment_id, config_id, workload_id, deployment_id, kind, total_cards, input_len_requested, output_len_requested, batch_size` |
| 完整性 | `planned_repeats, valid_repeats, status`；只有要求的重复全部有效才是complete，其余注明incomplete/blocked/not_run及原因 |
| 吞吐统计 | `output_token_throughput_median, output_token_throughput_min, output_token_throughput_max, total_token_throughput_median, total_token_throughput_min, total_token_throughput_max` |
| TPOT统计 | `tpot_mean_ms_median, tpot_mean_ms_min, tpot_mean_ms_max`；这里统计的是各轮均值，不是将所有请求混在一起求的分位数 |
| 数据质量 | `capacity_label, error`；容量/排队状态在重复间变化时明确标注，不选其中一轮代表全部 |

90个点均保留，包括4A2F和不成功的点。取中位数时不使用失败或未通过验收的测量；没有有效重复则统计列为空。

### configs.json和failures.csv

configs.json带回冻结profile的内容及hash，并按experiment_id/config_id关联实际观测：模型与checkpoint身份；shell-utils、vLLM、vLLM-Ascend、afd-plugin、AISBench版本/源码及补丁；CANN/torch/torch_npu；设备、DP/TP/EP、A/F rank、context、每DP max_num_seqs、MBT、图模式/桶、缓存、DBO、传输及模型/KV量化配置。另记录热身/重复顺序、实际CSV阶段与原始单位、精度依据及每个交付文件的行数/字段/缺失原因。配置意图和实际生效值分开，未知项如实记录。
同一config_id须指向同一模型/构建/生效服务配置，PID变化另由每轮evidence_id追溯。CSV列必须齐全，当前版本未提供的指标留空并在配置中说明，不能编造p50/p90或版本值。

failures.csv至少包含`experiment_id, config_id, workload_id, deployment_id, batch_size, repeat, attempt, status, error_category, error, action, retest_result, evidence_id`。错误类别按证据填写，不把未确认假设写成根因。

evidence_id在配置或单独产物索引中映射到原生结果、case.json、配置快照及日志的相对路径和hash。这些原件在绿区持久保留；允许携带文件时，建议附小体积原生CSV/JSON及case/配置副本，完整大日志按需提供。不要只返回无法在蓝区访问的路径作为全部交付。

## 八、回传方式、蓝区职责与结束

能携带文件时，把上述CSV和JSON组成一个交付包带回；没有自动传文件通道时，在绿区对话中分批打印可复制的CSV代码块及configs.json，供用户复制/保存给蓝区。逐轮和逐点表可按8K/16K/128K分别拆成3份，例如runs_16k_1k.csv、points_16k_1k.csv。代码块外标明文件名、批次i/n、数据行数和结束标记，每批带表头；不要把这些说明混进CSV内容。完整矩阵每种负载对应90条逐轮行和30条逐点行。不能只回截图、路径或几项平均值。

每完成一种负载可先回传该部分及未完成清单；所有部分使用相同字段和单位。回传前核对关联键唯一、逐点统计能由逐轮表重算、成功数/长度符合约定，去掉凭据和带认证信息的URL；必要的私有身份用一致别名处理，保留数据关联。

蓝区负责以BS为横轴、吞吐为纵轴，按8K/1K、16K/1K、128K/1K分3张主图，包含4条AFD和2条混部曲线，并按需配TPOT图。利用回传数据比较“同BS的吞吐/TPOT差距”和“同目标吞吐所需的最小已测BS差距”；两档之间的交叉先报区间，再决定补测。等卡数收益、资源差异、观测波动和不完整点分别说明。

绿区简短交接报告只写采集覆盖、失败/阻塞/未运行、数据口径和复验情况，不要求绘图或先判定优势区间。遇到说明书/脚本问题按问题库模板保留首次错误、定位依据、最小修复diff与复验结果，并更新相关索引。

本任务正式跑分全程不启用profiling。需要解释交叉点时由蓝区提出独立采集任务，profiler-on数据不进入本次吞吐基线。结束时清理本次拥有的服务并记录退出/资源状态，不触碰其他任务。
