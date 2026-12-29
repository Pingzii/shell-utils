# 当前 AFD 构建目标与历史复现边界

`scripts/afd_build_and_compile.sh` 的默认目标跟随 AFD 社区的 0.36 配套，
不是已有 GLM 0.34 实验容器的原地升级工具。

| 组件 | 当前目标 |
| --- | --- |
| vLLM | tag `v0.36.0`，commit `770a0d5eab903ce8c34f7fd24334cb190dabae94` |
| vLLM-Ascend | `86f638ed289d480cac305f2a94b1fdbfbe74f3b5` |
| afd-plugin | 默认从 `vllm-project/afd-plugin` 的 `main` 构建；记录实际 HEAD |
| torch | `2.13.0+cpu`，预装，不由脚本自动升级 |
| torch-npu | `2.13.0.post1+dev20261216`，预装，不由脚本自动升级 |
| triton-ascend | `3.6.0+dev20261215`，与上游 `===` 精确约束相同 |

依据是 [AFD 安装说明](https://github.com/vllm-project/afd-plugin/blob/09739909f6f802e826d5ec61fbada1e2ef01bc74/docs/installation.md)
和 [Ascend 固定版本 requirements](https://github.com/vllm-project/vllm-ascend/blob/86f638ed289d480cac305f2a94b1fdbfbe74f3b5/requirements.txt)。
Ascend 的 `.github/vllm-main-verified.commit` 是 main 线验证标记，
不能拿它替换上表 vLLM release pin。

## 执行前核对

- 使用独立且已确认兼容 CANN/driver 的 0.36 容器；旧 torch 2.10 容器会在 clone、
  force 清理或 pip 安装前被拒绝。实际 ABI/设备支持仍需目标环境验收。
- 默认 AFD URL 改为上游仓库，避免仍停留在 0.34 的个人 fork/main 与新依赖混配。
  已有 checkout 保留原 origin，不自动改远端；若其 pyproject 声明的 vLLM 目标仍为 0.34，
  在安装包前停止，不能仅靠新的默认 URL 将旧 checkout 视为已迁移。
  自定义模型分支需单独做 0.36 移植和精确版本记录；脚本没有任意 ref/SHA 环境覆盖。
- 精确 Triton dev 版本已安装时跳过预取；缺失时按
  [wheel 恢复说明](wheel_download.md)提供真实 wheel URL/大小。没有内置猜测的 dev 下载地址，
  不把 `3.6.0.post2` 当成等价版本。
- `scripts/vllm_build_latest.sh` 仍是独立的浮动 main 对照入口，不改成固定 0.36。
- 本次只做脚本、语法和模拟回归；不代表执行过真实 0.36 构建或 GLM 验收。

## 保留历史

`7dcdb690` 对应的 SAS backport manifest/hash、问题库中的旧故障、DeepSeek-V4.1
历史验证及 GLM 0.34 的实验结果不改写为 0.36。
新 Ascend pin 包含上游修复 `2b4c8960`，默认构建不再应用旧补丁。
需要复现旧栈时使用完整冻结的源码/补丁/依赖与启动配方，AFD 本身也要固定到原提交；
仅运行历史构建脚本却仍拉取浮动 AFD main，并不能复现旧环境。

新默认 pin 不触发已有 checkout 切换、容器安装、NPU 分配或模型启动。
`--force` 的源码清理及构建副作用仍按 [afd-build](../.agents/skills/afd-build/SKILL.md)执行。
