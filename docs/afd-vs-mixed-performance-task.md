# 绿区任务：AFD与原生混部的性能区间对比

请在本次指定的测试机和已分配设备上，使用shell-utils实际完成下述性能矩阵，回答两个问题：

1. 相同输入/输出负载下，AFD和原生混部分别在哪些全局BS点占优，优势区间如何随AFD拓扑变化？
2. 相同负载、相同BS、相同总卡数时，两者的吞吐和TPOT分别相差多少？

本任务是正式性能实验，与[整套skill实跑验收](green-skill-test-task.md)分开。优先复用已验收容器/构建，核对实际身份；不为跑矩阵默认重建环境。先读README性能入口、afd-serve/afd-accuracy/afd-performance及[性能协议](performance-protocol.md)，遇错按问题库处理。请实际执行并交付数据、图表和结论，不只返回计划。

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

等卡数比较：2A2F对4卡混部；6A2F和4A4F分别对同一组8卡混部。当前256专家、TP1、均匀EP协议不包含6卡混部，因此4A2F保留自身曲线及吞吐/卡，跨卡数比较须标明资源差异。这不代表所有模型或EP实现都永久不支持6卡。

## 二、固定条件与执行准备

- 从[性能profile模板](../scenarios/deepseek-v4-flash-perf.example.json)生成私有配置，填写实际模型路径、served name、容器、框架/算子/AISBench版本与补丁。启动和评测共用该配置，不复制另一模型的路径或历史参数。
- 首轮固定：AFD为gate-on-FFN、quant_mode=0；两类部署都使用DBO off、Graph FULL_DECODE_ONLY、prefix caching关闭。模型权重量化、KV策略、block size、图桶和调度参数保持选定profile的统一约定。quant_mode=0仅指AFD传输，不意味着权重/KV都是BF16。
- 每DP max_num_seqs和客户端BS分开，保持本轮服务端调度策略固定。拓扑改变会改变DP数量和总驻留能力，记录running/waiting、KV容量及抢占，不能把全局BS当作每rank物理decode batch。
- 每种负载按profile使用对应context，核对checkpoint支持及实际token总数；--context-limit不能扩大已运行服务的限制。长输入先做真实长度冒烟。
- 在同一组设备上顺序运行部署，记录设备映射与实际顺序；只温和停止本次拥有的进程。版本、权重或有效构建变化时另建实验身份，不将改前改后数据塞进同一基线。
- 正式性能前，每种部署须有适用的精度依据。需要新跑时用general_chat、GSM8K全量1319、输出预算2048，最低90%；记录两类部署的评分，未通过者停止正式性能验收。

## 三、工具怎么用及怎么检查配置

先执行`perf_matrix.py plan`和`serve --print`，核对完整矩阵及每个部署的实际启动参数。AFD先F后A；原生用mix_serve.sh，只加载ascend，不附加AFD connector。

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

## 六、最终分析必须回答什么

- 主吞吐指标为output token/s，total token/s另列；不同输入长度分图，不把不同负载的total吞吐直接混成同一收益。
- 每种负载分别画“BS—output吞吐”和“BS—TPOT”曲线，保留所有AFD拓扑和4/8卡混部，展示原始重复及范围；误差范围注明是观测范围，不冒充置信区间。
- 等卡数、同负载、同BS逐点计算：吞吐提升=(AFD/混部-1)×100%；TPOT降低=(1-AFD/混部)×100%。按3次吞吐中位及3次TPOT均值的中位比较，同时保留每轮TPOT mean/p50/p90。
- 每组采样点分为AFD同时占优、混部同时占优、吞吐/时延取舍或差异待确认。吞吐高但TPOT也高时保留取舍，不能擅自替用户设置TPOT门槛后宣布胜负。
- 对每种负载、每个等卡数组，总结观测到的优势BS集合、交叉落在哪两个已测BS之间，以及哪种AFD拓扑更合适。不要从5档BS推导连续精确边界。
- 重复范围重叠、方向不稳定或接近交叉处，先标证据不足；需要更多重复/中间BS时另建补测profile/root，保留主矩阵。3次齐全仅表示数据完整，不等于统计显著。
- 没有等卡数数据、基线未完成和拓扑结构无对应基线要分别说明；以case/summary原始状态核对，不能只读comparison.json标签。4A2F可展示吞吐/卡及TPOT，不能冒充等6卡收益。

## 七、交付与结束

交付总报告、summary.csv、comparison.json、上述曲线和原始产物索引。每轮保留版本/profile、有效AISBench配置、客户端与对应API日志、实际tokens、请求计数、起止时间、HBM及容量标记。
报告明确哪些点已完成、失败、阻塞或未运行，哪些曲线有完整重复，哪些结论需要补测。遇到说明书/脚本问题按问题库模板保存首次错误、定位依据、最小修复diff与复验结果，并更新相关索引。

本任务正式跑分全程不启用profiling。若需要解释某个交叉点，另建已测点的profiling任务，保持真实采样窗口及对应负载，不让profiler-on数据进入本次吞吐基线。结束时清理本次拥有的服务并记录退出/资源状态，不触碰其他任务。
