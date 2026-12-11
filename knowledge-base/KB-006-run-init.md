# KB-006 · 预取证目录无法初始化账本

| 字段 | 内容 |
| --- | --- |
| 阶段 | P0–P8 |
| 状态 | confirmed |
| 最近核对 | 2026-12-11 |
| 适用范围 | 已创建logs/evidence后才调用agent_run.py init |

## 现象与搜索词

`File exists`：P0日志已保存，但旧账本要求整个RUN_DIR不存在，init失败。

## 诊断与原因

先列目录，区分本轮预取证目录和已有账本。已有config/state/results或无关文件不能作为新run覆盖。

## 处理与复验

shell-utils `4568759` 起，[agent_run.py](../scripts/agent_run.py)可接收仅含 `logs/`、`evidence/` 的预取证目录，并保留原文件；已有账本或其他内容仍拒绝。用正常init接口，不手改state绕过检查。
复验初始化后原日志仍在、新账本正确创建，重复init被拒绝。配置/版本已变时使用新run，按契约引用可复用的前置证据。

## 验证历史与来源

2026-12-11现场反馈；目录保留和拒绝覆盖由[账本测试](../tests/test_agent_run.py)本地验证。
