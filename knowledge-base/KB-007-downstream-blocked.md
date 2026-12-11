# KB-007 · 上游失败后下游blocked无法入账

| 字段 | 内容 |
| --- | --- |
| 阶段 | P0–P8 |
| 状态 | confirmed |
| 最近核对 | 2026-12-11 |
| 适用范围 | agent_run.py record，下游因前置未通过而未执行 |

## 现象与搜索词

试图记录 `status=blocked` 时收到 `upstream gate is not passed`，下游只能留在pending，无法表达实际阻塞原因。

## 诊断与原因

旧门禁在读取目标状态前统一拒绝下游记录。确认本次是前置导致未执行，而非声称实际执行后failed；保存上游失败证据。

## 处理与复验

shell-utils `4568759` 起可用正常record接口提交blocked，工具自动附上 `blocked_by`。上游未通过时仍禁止记录下游passed/failed；不能修改冻结配置或伪造通过来绕过门禁。
核对report正确显示阻塞链，保留各阶段attempt。blocked的非零退出不代表结果文件未写入，退出约定见[运行契约](../.agents/skills/afd-e2e/references/run-contract.md)。

## 验证历史与来源

2026-12-11现场反馈；下游blocked可记录、passed/failed仍被拒绝，由[账本测试](../tests/test_agent_run.py)验证。
