# 使用指南目录

[返回仓库 README：工具索引、每个脚本的用途与 agent 调用说明](../README.md)

所有示例默认从仓库根目录执行。每个工具脚本开头提供可直接参考的用法、运行位置和前提；先选入口，再查看对应专题。

| 场景 | 文档 |
| --- | --- |
| Agent 端到端部署、skill 加载和运行记录 | [AFD Agent Skills](agent-skills.md) |
| 工具能力、真实参数、副作用和待建设 Gap | [能力映射](agent-capabilities.md) |
| 代理地址发现、配置与排障 | [代理说明](proxy.md) |
| 构建前 SSL 检查和隔离修复 | [SSL preflight](afd_preflight.md) |
| Triton 大 wheel 下载失败、续传和本地安装 | [wheel 下载恢复](wheel_download.md) |
| 精度/性能评测、GSM8K 部署、真实模型发现 | [AISBench 与 GSM8K](gsm8k.md) |
| 追踪上游 main 的独立构建 | [最新栈构建](vllm_build_latest.md) |
| AFD 性能实验 | [运行手册](afd_deepseek_v4_perf_green_runbook.md) |
| AFD schedule / 原生 vLLM HTTP Profiling 与离线 analyse | [Profiling 指南](profiling.md) |
| DeepSeek-V4.1 精度与性能验证 | [验证指南](DEEPSEEK_V41_AFD_TEST_GUIDE.md) |
| DeepSeek-V4.1 环境交接 | [交接说明](DEEPSEEK_V41_HANDOFF_TO_QINGYUAN.md) |
| Claude Code / inference-toolkit 部署 | [绿区 Agent 指南](green_zone_agent_serve_guide.md) |

完整仓库结构：

```text
README.md
scripts/
docs/
datasets/
tests/
```

构建工具依赖同目录的辅助脚本；精度评测需要 `datasets/` 内置资源。
`create_container.sh` 会在所选共享目录部署包含 `.git` 的真实 `shell-utils/` 仓库，可用 `git pull --ff-only` 更新。已有 Git 工作区保持不动；旧的无 `.git` 副本先整体备份，再迁移代理凭据/缓存，旧脚本修改留在备份中供合并。

历史文档中的具体模型版本、机器路径和实验参数仅用于对应场景，不应当作所有脚本的默认值。AFD 启动顺序为 F 后 A，评测请求连接 Attention API。
