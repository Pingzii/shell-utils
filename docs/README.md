# shell-utils 使用说明

仓库目录：

```text
scripts/    Shell 脚本及辅助工具
docs/       使用说明与运行指南
datasets/   GSM8K 原始压缩包、校验清单和许可
tests/      无硬件回归测试
```

以下命令均从仓库根目录执行。

```bash
# 创建或初始化容器（按实际镜像和容器名填写）
bash scripts/create_container.sh <IMAGE> <CONTAINER_NAME> host

# 容器内：扫描 SSL，必要时自动准备兼容环境
bash scripts/afd_build_and_compile.sh --preflight-only

# 容器内：首次完整构建
bash scripts/afd_build_and_compile.sh --force

# 已安装 AISBench 的旧容器补齐别名和内置 GSM8K
bash scripts/update_container_bashrc.sh
source ~/.bashrc

# 只部署内置 GSM8K
bash scripts/install_gsm8k.sh --required

# 统一测试入口：精度 / 性能
bash scripts/aisbench_test.sh accuracy
# 性能默认：16K 输入 / 1K 输出，请求128、并发128
bash scripts/aisbench_test.sh perf

# 无硬件回归测试
python3 -m unittest discover -s tests -v
```

构建相关脚本相互引用同目录文件。请保留整个 `scripts/` 目录；部署 GSM8K 时还需要同级 `datasets/` 资源。
`create_container.sh` 自动把初始化脚本、GSM8K 安装脚本及数据包同步到所选共享目录，复制后的平铺运行形式也可使用。

## 专题文档

- [代理自动解析与离线初始化](proxy.md)

- [SSL 扫描与自动修复](afd_preflight.md)
- [统一精度/性能测试、GSM8K 部署与服务发现](gsm8k.md)
- [最新 vLLM / vLLM-Ascend 构建](vllm_build_latest.md)
- [DeepSeek-V4.1 AFD 验证指南](DEEPSEEK_V41_AFD_TEST_GUIDE.md)
- [DeepSeek-V4.1 交接说明](DEEPSEEK_V41_HANDOFF_TO_QINGYUAN.md)
- [AFD 性能测试运行手册](afd_deepseek_v4_perf_green_runbook.md)
- [绿区 Agent Serve 使用说明](green_zone_agent_serve_guide.md)

历史运行记录中的其他机器绝对路径、实验输出目录和上游项目路径保持原意；执行仓库脚本时使用 `scripts/` 路径。

