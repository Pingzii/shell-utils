# Agent Skills 本地验证记录

## 0.36 构建目标更新（2026-12-29，本地分支）

- 分支 `fix/afd-stack-036-pins`，基于公开 main `b7ec1e2`；
  [当前构建目标](afd_build_target.md)固定 vLLM `770a0d5e` 与 Ascend `86f638ed`。
- 默认 AFD 来源改为上游 main，现有 checkout 保留 origin，但其声明仍为 0.34 时在包安装前拒绝。
  torch/torch-npu 按上游精确版本检查；Triton dev 版本不复用旧 post2 下载源。
- 定向单测 **34/34**：preflight/runtime/目标声明检查16项、wheel下载/构建模拟15项、
  历史backport幂等3项。仅本地fixture、HTTP服务和模拟依赖，没有导入真实torch_npu。
- 三个修改Shell脚本 `bash -n`、两个测试模块Ruff、skill/索引/相对链接校验和 `git diff --check` 通过。
- 未运行完整仓库套件；未安装/下载真实dev wheel、构建推理栈、修改容器或执行NPU测试。
  旧manifest/hash及实验记录保留原版本，不因修改默认pin而取得0.36验证结论。

日期：2026-12-10。基于 shell-utils `d6fec2d`，工作分支 `codex/afd-agent-skills`。
环境：Windows、Python 3.12.3、Git Bash、PyYAML 6.0.2；没有使用 NPU。

| 检查 | 结果 | 范围 |
| --- | --- | --- |
| skill-creator quick_validate | 7/7通过 | 七个SKILL.md的frontmatter和命名 |
| validate_agent_skills.py | 通过 | 七个UI元数据、相对引用、真实脚本路径和登记参数 |
| Bash语法 | 通过 | 17个原有Shell文件及18个文档Bash命令块；仅bash -n，未执行部署 |
| Ruff check/format | 通过 | 新增的两个Python工具和测试模块 |
| 门禁行为单测 | 11/11通过 | 精度/样本/基线限制、上游阻断、profiler污染、模拟证据拒绝、重试、配置冻结、锁、路径/凭据和报告 |
| CLI路径 | 通过 | 临时目录中init→record→report，重复init被拒绝；全部为模拟证据 |
| 完整测试（原基线） | 118项：110通过、7失败、1错误 | 独立未修改的d6fec2d worktree |
| 完整测试（本次改动） | 129项：121通过、7失败、1错误 | 原有失败项身份与基线逐项一致；新增11项全部通过 |
| git diff --check | 通过 | 新增和修改文件 |

## 原基线已有失败

- `test_container_resource_copy_includes_archive_helper_and_metadata`：测试按已不存在的注释锚点提取脚本，setup报错。
- `test_proxy.py` 的7项：bridge loopback、无效地址、初始化/重复初始化、offline别名、旧模板迁移和refresh状态。部分fixture未满足当前脚本要求的完整服务启动器目录；不将全部归因于Windows。

本次不修改这些已有测试或生产部署脚本。独立基线对照确认本次没有新增失败；不能宣称全仓测试全绿。

最初Windows的core.autocrlf转换改变了`GSM8K.LICENSE`字节，导致额外hash及accuracy相关失败。验证时恢复为Git原始字节，再在同条件下对照；未修改许可证内容、hash清单或校验规则。

## 未执行与不能推导的结论

没有连接116/125/126，没有创建/删除容器、占用NPU、启动AFD、跑真实精度/性能或采集Profiler。
没有把模拟账本的hardware标签当作设备证据；没有声称新Agent已在真实harness自主完成端到端部署。
运行记录工具只检查结构化门禁和文件存在，证据内容真实性及具体授权仍由执行Agent核实。
现有脚本TLS、版本pin、服务生命周期、评测版本适配和Profiler的Gap见[能力映射](agent-capabilities.md)。后续增量能力分别记录如下，不由历史Gap判断当前脚本行为。

## Profiling 增量验证

随后根据用户提供的AFD采集/解析脚本和vLLM-Ascend官方服务Profiling指南，补入角色环境、单角色启动与离线analyse入口，并更新skill。

- 新增 `tests/test_profiling.py`：12项通过；验证source导出、无副作用print、参数/退出码、旧目录保护、缺侧/缺trace/空产物/数量失配、analyse未产物或异常、无需NPU导入的check-only及summary不覆盖。
- 原11项账本门禁测试重新执行全部通过；新增/修改Python的Ruff check/format通过。
- 全部21个Shell脚本和相关文档Bash示例通过语法检查；七个skill的格式/引用/登记脚本参数检查通过。
- 上表的129项全仓记录是Profiling增量前的结果；增量本轮运行的是上述定向测试，不将其冒充新一轮全仓通过。
- 未执行真实vLLM/AFD服务、start/stop HTTP请求或NPU analyse；解析测试使用临时目录和替代analyse函数。

## Profiling 分析能力增量验证

读取 awesome-mindie-skills 目录实际链接的固定版本采集/分析说明后，补入逐rank分析参考与本仓独立实现的 `summarize_profile.py`。

- `test_profile_summary.py`：8项通过，覆盖跨流并集与间隙、窗口边界、shape/dtype/core隔离、BOM/空行/多行CSV的证据位置、缺失组和不同count对照、错误字段/单位/数值/设备、离线CLI和输出不覆盖。
- 原采集/解析12项及账本11项重新执行全部通过；本轮定向合计31项通过。
- 七个skill的quick_validate、引用/脚本参数检查、Python Ruff check/format及文档Bash示例语法检查通过。
- 未重跑全仓测试；原基线失败记录仍见上文。本轮没有调用NPU、启动服务、发送profiler控制请求或跑真实trace，不能将临时CSV的行为检查说成设备性能验证。

## 通用 Skill 与模型场景分离

七个skill及共享参考移除具体模型名称、专属特性和历史模型手册入口；通用模板清空版本、拓扑与负载默认值，新增独立场景契约。已有模型配置保留在 `scenarios/`，仅在用户明确选择时加载。

- profiling启动器现要求显式 `--serve-script`，包括预览；新增缺参回归检查，确认未启动服务、未创建采集目录，也不回退到预设模型。
- 采集/解析13项、汇总8项、账本11项，本轮定向合计32项通过。
- 七个skill的quick_validate、通用文档的链接/参数检查、变更Python的Ruff及相关Bash语法检查通过；通用模板和场景示例均通过JSON解析。
- 通用流程不等于运行时支持全部架构；各模型仍由场景选择被测框架已支持的启动和评测路径。本轮未执行设备任务，也未重跑全仓测试。

## 精度下限与特性影响分别记录

按用户约定，本轮场景的GSM8K最低线设为90%，特性评估采用关闭/开启对照并记录pp差值。通用skill和空白模板不写死具体分数；未指定下降容差时只报告差值，不增加默认回归门禁。

- 账本18项通过：新增验证绝对范围、从基线文件计算差值、覆盖输入的伪差值、对照证据/单变量复核缺失、基线质量和数据集/样本匹配、显式下降容差、失败保留差值和无分数blocked记录。
- 原profiling13项和汇总8项通过，本轮定向共39项通过；Ruff、七个skill及链接/参数检查、JSON解析通过。
- 测试使用本地临时结果文件，验证记录和门禁逻辑，未运行模型或生成真实精度结论；没有重跑全仓测试。

## 设备实跑反馈后的工具修正（2026-12-11）

依据用户提供的真实设备记录，补入以下可本地复核的修正，未将机器地址、账号、容器身份或原始记录发布到仓库：

- 保留现有源码基线，将上游 `2b4c8960` 的生产文件变更作为固定hash的兼容补丁；补丁能干净应用到精确基线，两份Python文件语法检查和三组设备核数的定容逻辑通过。本方案与现场单独的动态numel补丁不同，目标设备启动仍待复测。
- 构建stamp记录tracked diff指纹，兼容当前/旧API库名；构建日志的代理URL脱敏。
- 容器 `--no-enter`、非TTY返回；不保存认证时采用Git runtime环境配置，并测试重复source、失败回滚和隔离的容器初始化。测试只运行本地模拟Docker。
- 允许只有logs/evidence的预取证目录初始化；允许下游blocked，仍拒绝绕过上游记录passed/failed。
- 精度并发可配置；性能配置在改写前加载以检查依赖；缺失依赖明确报错，不自动降级包。
- 解析过程逐trace输出进度；汇总支持真实Step Id，缺失时拒绝推断。

最终本地全仓：169项，161通过、7失败、1错误。另建未修改的 `097febc` worktree独立复跑：157项，149通过、7失败、1错误。两侧失败身份逐项一致，均为此前记录的7项代理旧fixture及1项部署旧锚点；新增12项全部通过。Ruff、Shell语法、文档命令和补丁checksum检查通过。源代码应用/模拟核数计算不等于NPU验证，不能据此宣称新兼容补丁已在设备通过。

## 问题库与skill分层（2026-12-11）

- 新增 `knowledge-base/`：阶段/报错关键词索引、20个条目与维护模板。区分confirmed、investigating、reference和superseded，修复验证范围另行记录。
- 将旧故障表、构建/评测恢复细节及具体profiling判读案例迁出skill；七个入口保留按需查库与回写规则，公共契约说明只读环境如何保存问题草稿。
- 七个skill的quick_validate、全仓引用/真实脚本路径与参数检查通过；索引检查覆盖条目漏项、重复及ID唯一性。用只读模拟索引内容验证漏项和重复项能被检出。
- SAS与pkg_resources关键词、P7阶段检索能定位对应条目；Ruff及diff空白检查通过。此轮只调整文档和静态校验器，未改部署/评测/采集脚本，未重复设备验证或全量单测。

## 流式性能与多拓扑协议（2026-12-12）

按用户评审将性能与精度API彻底分开：perf只修改stream_chat，accuracy保留general_chat。统一参数/上下文、缓存、原生基线、服务身份和矩阵证据协议，详见[评审处理记录](reviews/2026-12-12-performance-skill-review.md)。未找到的旧a5-afd-*目录及另一份shell-utils-main副本不声称已更新。

- 完整回归188项：180通过、7失败、1错误；失败身份逐项比对前一轮169项日志和独立097febc基线日志均相同，没有新增失败。
- 本轮定向78项通过：benchmark44、阶段账本21、性能协议13。最后修正accuracy快照的独立输出预算及缺配置快照拒绝后，分别重新跑benchmark44和协议13通过；随后扩展字面凭据快照脱敏，相关用例单独复验通过。全仓记录不是这些尾部修正后的重复全仓运行。
- 新增19项均通过；覆盖两份API配置隔离、缺stream时不回退、context提前拒绝、流式证据/请求计数、SSE与非SSE、原生CSV/JSON及显式单位、所选EP规则、配置恢复/外部改动保护、等卡数摘要、失败/重试和错误服务拒绝。
- 七个skill的quick_validate、链接/脚本参数/问题索引检查通过；四个变更Shell入口及33个相关文档Bash命令块通过语法检查。新增Python与账本/协议测试Ruff check/format通过；已有benchmark测试文件保留未修改函数的原排版，Ruff check通过。
- 通用skill/共享参考无具体模型或Engram内容；选定模型/负载只放独立场景。认证URL新增行扫描无命中，测试中的既有假凭据拒绝fixture不作为真实凭据发布。
- 未连接目标设备、创建容器、启动模型或采集真实TPOT。矩阵的270个run是计划规模，不是完成记录；现场仍须核对版本、长context容量、流式/服务归属及每个点的原生报告。

## 使用说明书与索引维护（2026-12-12）

- README补性能任务入口与字段落点，docs/README按任务提供最小阅读路径；场景、专题、问题库和历史材料分别索引，补齐工具目录中的共用助手、profiling分析和账本入口。
- 工具登记和README先覆盖32个脚本，skill使用指南覆盖7个入口。校验器核对新增脚本登记、工具导航和skill导航；采用三组只读故障注入，分别移除登记/工具入口/skill入口后均能检出，未改动真实文件制造故障。随后合并远端f17fe86新增的host-UVA探针，校验器实际检出其README索引缺失；补齐后覆盖33个脚本。
- 七个skill格式、相对文件引用、登记参数及索引检查通过；变更校验器Ruff check/format通过；四份相关说明中的15个Bash命令块通过语法检查。
- 按说明分别生成4A2F/16K/1K/BS128、4A2F/128K/1K/BS512、8卡混部/128K/1K/BS512的临时单点profile。plan均为3条重复，serve --print的设备/rank/context与选择一致；仅执行只读计划/预览，未启动模型或访问NPU。
- 本轮未修改推理/评测执行逻辑，没有重跑完整单测或设备验证；此前性能及设备支持的验证边界保持不变。
- 远端探针实现原样保留；容器skill仅保留按场景调用的通用入口，具体故障判读转到KB-022。本轮未执行需要NPU的host-UVA探针。

## 绿区任务说明交付（2026-12-12）

- 新增[整套skill实跑任务](green-skill-test-task.md)与[正式AFD/混部性能任务](afd-vs-mixed-performance-task.md)，分别定位小范围功能闭环和完整BS优势区间测量；README及任务导航已登记，静态引用检查覆盖两份文件。
- 正式任务按现有profile做只读plan，核对90个参数组合、270条重复及请求数=4×全局BS；任务中的Bash示例语法检查、索引/引用检查和变更校验器Ruff通过。
- 本轮只交付并检查任务说明，未执行绿区模型、精度、性能或profiling，不将任务计划计作已完成设备测试。
- 按用户分工更新正式任务：绿区仅采集/核验并回传runs.csv、points.csv、configs.json及failures.csv，蓝区负责绘图和区间分析。字段来源逐项对照case/profile及原生指标解析器；明确现有summary并不自动导出全部交接字段。本轮检查的是文档与字段来源，没有新增或验证完整交接包导出器。

## 绿区中途反馈后的续跑修正（2026-12-12）

- 用户报告AFD单点已完成P0–P6，原生混部尚未执行。任务补充恢复步骤：优先同口径混部P3–P6，profiling后置；按用户授权补装必要依赖并记录影响，明确此轮小闭环是6条正式重复/2个参数点。
- 确认旧矩阵在ss缺失时会把空监听集合误判为服务身份错误，新增run前依赖检查，明确提示ss缺失、不可执行和非零退出，处理方法与现场修复范围记入KB-023；不自动安装包或绕过归属校验。
- test_perf_protocol.py定向14项通过：新增缺失/损坏ss验证，扩充8卡混部和4A4F的context、调度、DP/TP/EP、图桶、缓存/DBO命令对齐检查。测试使用假vllm与本地fixture，不代表原生8卡已在NPU启动或跑分成功。
- Ruff、相对引用/索引和相关命令语法检查通过后提交；未重新运行完整单测，没有在本轮蓝区连接绿区、安装容器包或采集新的硬件性能。

## 绿区完整小闭环报告复核（2026-12-12）

- 用户报告AFD与原生混部均完成P0–P6及profiling采集/解析；设备事实、单点比较与材料缺口记录在[复核文档](reviews/2026-12-12-green-skill-validation-review.md)，不发布原始私有日志。原生profiling分析正文未随文本附全，不能由目录数追认为已核验分析。
- 对照固定pin的vLLM插件加载器和Ascend entry points，修复mix_serve.sh只选择平台而未注册模型的问题；矩阵接受合法原生插件集合并继续排除afd。未修改AFD启动器或推理栈。
- KV容量证据提前校验类型、正整数元素及独立副本数；summary补导出已解析的TTFT/E2EL分位数、请求计数与长度范围。旧字段与比较公式不变，缺失值仍留空。
- test_perf_protocol.py共16项通过；新增容量非法值/副本数提前拒绝，扩充插件遗漏、误含afd、顺序及名称检查，并验证summary保留分位数和空字段。均为本地模拟/离线测试，不是蓝区重新执行设备任务。
- KB-023保留ss缺失；两个新问题登记为KB-024/025，与绿区临时编号做显式映射，避免重号。完整仓库测试未重跑。
