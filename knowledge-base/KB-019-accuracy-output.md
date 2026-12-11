# KB-019 · 最终回答为空、疑似截断或精度异常

| 字段 | 内容 |
| --- | --- |
| 阶段 | P4/P5 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | chat smoke、reasoning/content返回和逐题评分 |

## 现象与搜索词

API返回成功但最终 `content` 为空；只有reasoning；缺少 `answer:` 标记；`finish_reason=length`；评分低于预期。

## 诊断与原因

检查原始响应中的content/reasoning、finish_reason、输出token数和评分器提取结果，分别统计失败请求、实际截断与无法提取答案。缺标记不等于截断，字符数也不是token数；没有停止原因时保留未知。
核对数据集、样本量、prompt/few-shot、checkpoint、tokenizer、采样和输出预算。非空回答只是链路证据，不证明答案正确。

## 处理与复验

当前[API smoke](../scripts/test_openai_api.sh)可能对reasoning-only打印PASS；P4仍要求真实最终content。它无 `--max-tokens` 参数，需要调整预算时使用当前实际客户端接口，保存命令和响应。
精度复验使用相同条件的特性off/on与逐题证据，不能以reasoning为由忽略评分或放宽用户标准。少量重复及差值变号不证明无损失，更不能给出损失上界。
绝对精度和特性差值按[精度流程](../.agents/skills/afd-accuracy/SKILL.md)分别验收；输出/服务配置实质改变后新建run，保留原失败。

## 验证历史与来源

原skill输出判读规则，以及2026-12-11实跑报告中“缺答案标记即疑似截断”的待核对项；当前没有据此认定实际截断比例。
