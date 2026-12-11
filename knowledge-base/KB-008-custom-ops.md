# KB-008 · 算子库名误报与AFD_OPS_OK的边界

| 字段 | 内容 |
| --- | --- |
| 阶段 | P2 |
| 状态 | confirmed |
| 最近核对 | 2026-12-11 |
| 适用范围 | 自定义算子产物名已改为libafd_cust_opapi.so的构建 |

## 现象与搜索词

日志WARN称 `libcust_opapi.so not found`，实际有 `libafd_cust_opapi.so`；或已有 `AFD_OPS_OK`，但目标SOC的kernel或所需mode/dtype能力仍缺失。

## 诊断与原因

先看真实产物路径和当前loader加载的库，区分旧文件名检查的假阴性与真实缺产物。文件存在、namespace注册和目标算子可执行是不同证据。

## 处理与复验

shell-utils `4568759` 的构建脚本接受当前与旧API库名。按当前loader接口检查导入、实际加载路径、SOC对应kernel，以及场景需要的schema/能力。文件缺失或加载不匹配时P2不能通过；不能因为日志打印marker就继续设备验收。
检查方法和产物根目录见[构建流程](../.agents/skills/afd-build/SKILL.md)，不要复制其他版本的路径并宣称当前文件已存在。

## 验证历史与来源

旧文件名假阴性由2026-12-11用户实跑报告记录，`4568759` 已修检查。该修正本身未重跑目标设备构建，不证明所有算子能力都可用。
