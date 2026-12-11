# KB-010 · Profiling窗口未覆盖负载或缺少Step Id

| 字段 | 内容 |
| --- | --- |
| 阶段 | P7 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | AFD按runner step采集；逐rank trace与kernel_details.csv |

## 现象与搜索词

解析完成但只有startup/dummy/capture；目标decode没采到；A侧CSV有 `Step Id` 而F侧没有；kernel总数与目标工作量不符。

## 诊断与原因

插件原生默认schedule与shell-utils wrapper示例不是同一配置。以实际worker收到的角色环境为准，用wrapper的 `--print` 保存解析值；启动warmup/profile/capture可能消耗step。相同A/F计数配置不等于窗口已对齐，Graph桶数也不等于runner步数。
检查trace中的step、请求时间、初始化和目标负载区间。不要把固定skip/active作为所有部署的通用值，扩大active会增加启动trace和解析成本。

## 处理与复验

- CSV真实带Step Id时用 `summarize_profile.py --step`，只统计对应本地标记的kernel；未标记工作被排除，跨度不自动等于完整forward。
- F侧缺字段时，从自己的trace核对通信stream、层/请求/stage边界，用 `--window` 选择本地时间窗，并保留边界及跨界kernel数量。工具不会借用A侧编号或自动补字段。
- 没有共同标记或可靠时钟对齐时，只报告该窗口的分布；不能把F调用数除以A步数，也不能由尾部固定毫秒窗推导同一步关键路径。
- HTTP原生采集和AFD schedule按[采集指南](../docs/profiling.md)分别控制；需要重采时在新输出目录复验目标负载与各rank覆盖。

## 验证历史与来源

2026-12-11用户反馈包含启动采集和FFN缺字段现象。shell-utils `4568759` 的[汇总测试](../tests/test_profile_summary.py)验证真实step过滤及缺字段报错；未修改FFN profiler，也没有生成新的跨设备对齐证据。
