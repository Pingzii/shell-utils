# AFD Agent Skills：从部署目标到可追溯验收

工具仓库是 [Pingzii/shell-utils](https://github.com/Pingzii/shell-utils)，提供 Linux / Ascend 环境中的容器初始化、框架构建、双角色服务、评测与 profiling 脚本。Skill 指导 Agent 使用这些工具并检查证据；具体模型和参数由场景提供。[共享入口](../.agents/skills/afd-e2e/references/run-contract.md#shell-utils-是什么如何获取)介绍仓库获取、目录职责和运行位置，所有专业 skill 都读取这一入口。

体系为 **1个端到端主skill + 6个可独立使用的专业skill**。Agent按需读取说明，使用当前harness的终端/文件工具执行现有Shell Utils；不假设跨skill函数调用、常驻调度服务或SSH能力。
通用层只描述方法、检查和证据。模型、启动脚本、架构特性、拓扑及负载由[场景配置](scenario-contract.md)提供；换模型选择相应场景，不改七个skill。历史模型文档仅在该场景明确引用时读取。
故障案例独立放在[问题库](../knowledge-base/README.md)：正常执行按skill推进，遇错再检索索引、读取相关条目；新问题和验证结果继续回写问题库，不累积进skill。

```mermaid
flowchart TD
    U[用户目标与授权] --> E[afd-e2e 编排与阶段门禁]
    E --> C[afd-container P0/P1]
    C --> B[afd-build P2]
    B --> S[afd-serve P3/P4]
    S --> A[afd-accuracy P5]
    A -->|达标| P[afd-performance P6]
    A -->|失败或缺阈值| X[停止后续验收并保留证据]
    P -->|请求或异常| T[afd-profiling P7]
    P --> R[P8 报告]
    T --> R
    X --> R
    E -.记录.-> L[agent_run.py 本地账本]
```

## 职责和入口

| Skill | 独立使用的问题 | 核心决策 |
| --- | --- | --- |
| [afd-e2e](../.agents/skills/afd-e2e/SKILL.md) | 多阶段部署 | 规划、复核复用证据、失败停止并报告 |
| [afd-container](../.agents/skills/afd-container/SKILL.md) | 容器创建/复用 | 实际SOC、owner/资源、固定挂载是否适合 |
| [afd-build](../.agents/skills/afd-build/SKILL.md) | 构建或复用 | 安装身份而非stamp，TLS/force授权，算子/库实测 |
| [afd-serve](../.agents/skills/afd-serve/SKILL.md) | AFD双端或原生基线生成 | AFD先F后A及握手；混部单服务；最终非空content |
| [afd-accuracy](../.agents/skills/afd-accuracy/SKILL.md) | 精度验收 | 场景数据集/评测器、用户阈值、样本、baseline/容差 |
| [afd-performance](../.agents/skills/afd-performance/SKILL.md) | 吞吐与时延 | 精度先通过、profiler-off、stream/token口径一致 |
| [afd-profiling](../.agents/skills/afd-profiling/SKILL.md) | 瓶颈证据 | 按版本发现接口，核对窗口/时钟，区分观察与假设 |

每个skill包含输入、前置、流程、真实命令、验收、授权与输出，以及问题库查询入口。共享执行契约在 `afd-e2e/references/`；具体报错、适用版本、根因、处理与验证历史在 `knowledge-base/`，现有工具及缺口见[能力盘点](agent-capabilities.md)。

## 安装或加载

克隆完整仓库，保留 scripts/docs/datasets/scenarios/patches/knowledge-base/.agents/skills，不只复制SKILL.md。支持项目级 `.agents/skills` 的harness按其发现机制加载；否则提供仓库内SKILL.md的绝对路径，由Agent直接读取。
若环境支持 `$CODEX_HOME/skills`，可安装七个目录的符号链接；同名入口存在就停，不覆盖其他skill。下面只供选择执行，本次未改用户全局安装：

```bash
export SHELL_UTILS_ROOT="$(pwd -P)"  # 在完整仓库根目录
SKILL_DEST="${CODEX_HOME:-$HOME/.codex}/skills"
mkdir -p "$SKILL_DEST"
for name in afd-e2e afd-container afd-build afd-serve afd-accuracy afd-performance afd-profiling; do
    if [ -e "$SKILL_DEST/$name" ] || [ -L "$SKILL_DEST/$name" ]; then
        printf 'Skill already exists: %s\n' "$name" >&2
        exit 1
    fi
done
for name in afd-e2e afd-container afd-build afd-serve afd-accuracy afd-performance afd-profiling; do
    ln -s "$SHELL_UTILS_ROOT/.agents/skills/$name" "$SKILL_DEST/$name"
done
```

实际命令仍在 SHELL_UTILS_ROOT 运行；相对参考以仓库内真实skill路径解析。若harness从安装链接解析，应读取仓库对应文件。Windows可直接提供源文件绝对路径，不要求管理员符号链接。
`agents/openai.yaml` 只提供UI名称/默认提示；没有禁用自动发现，也不承担执行或相互调用。高风险动作仍需明确授权。

## 完整调用示例

> 使用 $afd-e2e。shell-utils在 /home/my_afd/shell-utils，读取我指定的场景文件和验收配置。按其中的权重、版本、拓扑、启动脚本、数据集与负载执行，从容器检查到性能测试，异常再采profiling。先检查已分配资源，保存每个阶段的实际命令与结果。

Agent执行闭环：

1. 加载主skill，检查宿主/镜像/实际设备、权限和端口；从已有记录补上下文，未知checkpoint/精度标准须补齐。
2. 新建run，按需加载专业说明；复用容器/构建也核对当前身份，不能只看目录存在。
3. 遇到build/preflight内部关闭TLS时提出具体例外授权或安全改进；无授权就blocked并报告。
4. 从场景读取启动脚本和实际参数。AFD先F后A并确认双端/connector；原生基线只启动该场景的单项服务。API模型名和最终回答通过后才运行配置指定的精度评测。
5. 提取真实评分并应用用户标准；失败保留样本并停止P6。通过后串行扫并发，保存profiler-off原始轮次。
6. 性能异常时按[Profiling指南](profiling.md)选择AFD schedule或原生vLLM HTTP控制，单独采集/解析；用`summarize_profile.py`对逐rank kernel表选窗、汇总和对照，再按[分析判据](../.agents/skills/afd-profiling/references/analysis.md)关联原始证据与候选解释，不污染P6。
7. P8报告记录通过/失败/未请求、版本、干预、产物和剩余问题。

任一阶段遇错时，按问题库执行“保存现场→检索→核对条件→诊断/修复→复验→更新条目”。根因未定也可记录investigating；仓库只读则保存本轮问题草稿。提交和发布按任务已有授权处理，具体维护规则与模板集中在问题库。

空白配置模板见 [agent-skills.example.json](agent-skills.example.json)，具体参数按[场景契约](scenario-contract.md)填入；账本命令和JSON格式见[运行契约](../.agents/skills/afd-e2e/references/run-contract.md)。
账本实际约束阶段依赖、精度、样本量、profiler污染、attempt和冻结配置；**不鉴别设备证据真实性，不授予操作权限**。

独立调用也可直接说“使用 $afd-build 核对现有产物能否复用”“使用 $afd-accuracy 按所给阈值验收”“使用 $afd-profiling 分析已有A/F trace”。独立性能任务仍须复核前置精度证据。
单点或矩阵性能先读[README性能入口](../README.md#给绿区-agent性能任务入口)及[性能协议](performance-protocol.md)。性能使用stream_chat，精度使用general_chat；单点要筛选profile的BS、负载和部署，不能把完整矩阵意外全部执行。

## 检查与边界

```bash
python3 scripts/validate_agent_skills.py
python3 -m unittest discover -s tests -p 'test_agent_run.py' -v
python3 -m unittest discover -s tests -v
```

静态检查核对七个frontmatter/UI、问题索引、引用和已登记脚本参数；单测验证门禁与记录行为。这些不证明Agent已在真实harness完成部署。
本次执行结果、原基线失败对照和验证边界见[本地验证记录](agent-skills-validation.md)。
工具改动及其本地验证范围以[验证记录](agent-skills-validation.md)为准。本页不是设备执行证明；实际设备、模型支持、精度和性能仍需按流程取证。
