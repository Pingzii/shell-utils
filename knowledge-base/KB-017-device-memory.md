# KB-017 · 设备、SOC或内存条件不符

| 字段 | 内容 |
| --- | --- |
| 阶段 | P0/P1/P3 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | 设备不可见、SOC不符、HBM或共享内存不足 |

## 现象与搜索词

无NPU、`SOC_VERSION` 与实际设备不同、kernel架构不匹配、out of memory、`/dev/shm`不足。

## 诊断与原因

核对宿主与容器的 `npu-smi info`、devices/driver/CANN挂载，在实际容器source `scripts/detect_soc.sh`。镜像ENV不是芯片证据，探测失败不能猜SOC。
内存问题分别记录权重、rank布局、KV/context、共享内存预算和实际占用；刚崩溃重启先排除[本轮残留](KB-005-worker-residue.md)。不同checkpoint和配置不能沿用历史容量结论。

## 处理与复验

先核对场景资源是否满足，再由现有授权确定调整；不擅自扩大devices、占用其他卡或改变模型计算语义。共享内存预算按当前模型和宿主容量确定，不将示例值当通用要求。
复验实际设备/架构、可用资源、目标kernel和真实请求。SOC改变会使旧构建不可复用，资源或配置改变按运行契约新建run。

## 验证历史与来源

从原skill排障表迁出；诊断入口见[探测脚本](../scripts/detect_soc.sh)和[容器流程](../.agents/skills/afd-container/SKILL.md)。本条未推断任何具体机器的平台故障。
