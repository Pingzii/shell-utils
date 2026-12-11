# KB-001 · DSA SAS metadata 尺寸不匹配

| 字段 | 内容 |
| --- | --- |
| 阶段 | P3 |
| 状态 | confirmed |
| 最近核对 | 2026-12-11 |
| 适用范围 | vLLM-Ascend `7dcdb690caf879a17ab07382880d5773f5202e20`；实际设备/算子返回的metadata与固定buffer尺寸不一致 |

## 现象与搜索词

`expanded size of the tensor (2048) must match the existing size (1024)`；栈指向 `dsa_v1.py` 的 `_build_sas_metadata`，赋值 `output[: self.sas_metadata_buffer_size] = sas_metadata` 失败。Graph capture和eager启动dummy batch均可能触发，`/v1/models` 曾返回200也不证明worker正常。

## 诊断与原因

保存完整首错、实际芯片、CANN/算子版本、KV格式、源码SHA和dirty diff。核对是不是这条赋值及相同返回shape，不能将任意2048/1024报错归为此问题。
该基线固定规划SparseFlashMla类metadata宽度；[上游 `2b4c8960`](https://github.com/vllm-project/vllm-ascend/commit/2b4c8960cea4e68f7b021f4e2707d100e52e9ee7)改为按设备AIC/AIV核数定容。

## 处理与复验

当前[构建脚本](../scripts/afd_build_and_compile.sh)在固定基线上应用[兼容补丁清单](../patches/vllm-ascend/manifest.json)。先读[补丁说明](../patches/vllm-ascend/README.md)，核对实际加载路径和补丁状态，避免重复套用不同方案。不能仅按提交日期升级整个依赖栈，也不能将切eager作为修复。
复验需要在目标设备完成启动和真实生成，确认worker存活、A/F日志无相同首错；重启前检查[本轮残留](KB-005-worker-residue.md)。

## 验证历史与来源

- 2026-12-11用户实跑反馈：现场另一个按metadata实际 `numel()` 定容的补丁（+17/−7）后，Graph启动和chat通过；原始diff及日志保留在设备侧，未收入公共仓。
- shell-utils `4568759`：纳入的是上游按核数定容方案，**不是现场numel方案**。精确基线应用、Python语法和模拟核数计算已通过；该backport的目标设备启动仍待复验。
- 自动化保护见[补丁应用测试](../tests/test_stack_backports.py)。本地测试不代替设备验证。
