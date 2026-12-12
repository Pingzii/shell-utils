# AFD 与原生混部性能对比：执行入口

此旧手册已由[流式性能比较协议](performance-protocol.md)和[独立场景配置](../scenarios/deepseek-v4-flash-perf.example.json)替代。原文的六卡混部配方、非流式性能路径和固定context不再作为执行依据。

本轮从场景模板创建私有配置，填写实际模型、容器和版本。按新协议先生成计划、核对精度与服务，再扫负载/拓扑/并发和重复；性能使用stream_chat，精度仍用general_chat。拓扑、负载及预算不在本页另存一份。

当前TP1/256专家均匀EP场景用四卡、八卡原生混部配等卡数AFD。4A2F没有本协议下的六卡基线，只报告自身曲线；这不是所有后端永远不支持六卡的声明。

通用流程见[性能skill](../.agents/skills/afd-performance/SKILL.md)，异常按[问题库](../knowledge-base/README.md)索引查找。场景模板和本地模拟检查不能代替目标设备验收。
