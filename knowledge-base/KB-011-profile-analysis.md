# KB-011 · 离线analyse无进度或产物不完整

| 字段 | 内容 |
| --- | --- |
| 阶段 | P7 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | torch_npu离线analyse、parse_profiles.py |

## 现象与搜索词

解析耗时长、SSH会话timeout；未生成 `trace_view.json` / `kernel_details.csv`；缺侧、数量不足或目录名称与默认 `*_ascend_pt` 不同。

## 诊断与原因

先确认原解析进程是否仍在运行，再检查对应torch_npu、源目录、当前产物和资源。连接超时不等于解析进程已退出；重复启动可能同时写同一产物。原始目录存在不证明flush完成或analyse成功。

## 处理与复验

按[解析指南](../docs/profiling.md#离线-analyse-与完整性检查)选择实际layout/目录pattern和所需文件；用真实拓扑与每rank输出数设置数量。当前工具逐trace将CHECK/ANALYSE/完成和耗时写到stderr，stdout保留最终JSON。
长任务使用harness持久会话并保存日志。解析返回后仍须检查要求产物非空、失败数与缺目录；新summary不覆盖旧文件。目录数量达到期望不证明rank唯一性，需核对PID/设备/rank映射。
目标文件已齐可用 `--check-only` 验证，不需要再次启动NPU服务。没有符合采样目标的工作负载证据，不能将“文件齐全”写成稳态采集通过。

## 验证历史与来源

2026-12-11用户报告离线解析8份trace耗时约16分钟。`4568759` 新增stderr进度，[解析测试](../tests/test_profiling.py)本地通过；本条不承诺缩短analyse耗时。
