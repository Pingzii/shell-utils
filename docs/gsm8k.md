# 内置 GSM8K 数据集

`datasets/gsm8k.zip` 是从用户指定的 OpenCompass 数据源下载的原始压缩包，不重新打包。

- 原始地址：http://opencompass.oss-cn-shanghai.aliyuncs.com/datasets/data/gsm8k.zip
- 下载使用的 HTTPS 地址：https://opencompass.oss-cn-shanghai.aliyuncs.com/datasets/data/gsm8k.zip
- 原始 GSM8K 项目：https://github.com/openai/grade-school-math
- 原项目 MIT 许可见 [`datasets/GSM8K.LICENSE`](../datasets/GSM8K.LICENSE)。
- 包大小：3,409,276 字节。
- SHA256：`5e90449bd5ed9c728dd32fc0c36a21c2cb02fd1fe38cb00fcf5672fcf3dc9378`。

| 文件 | 行数 |
| --- | ---: |
| train.jsonl | 7473 |
| test.jsonl | 1319 |
| train_socratic.jsonl | 7473 |
| test_socratic.jsonl | 1319 |

[`datasets/gsm8k.manifest.json`](../datasets/gsm8k.manifest.json) 记录原包及四个文件的大小、行数和 SHA256，部署前全部校验。
部署只读取清单中的四个 JSONL，不直接 extractall；MIT 许可一并复制到目标 LICENSE。

## 自动部署

- `create_container.sh`：宿主机将数据包和 `install_gsm8k.sh` 一起复制到所选 /home 共享目录；容器初始化时，AISBench 已安装则自动部署，未安装则提示暂缓。
- `update_container_bashrc.sh`：旧容器更新别名时同步部署。
- `aisbench_gsm8k.sh`：安装/定位 AISBench 后，从本地数据包补齐数据，不再临时下载 OSS 数据。

目标包路径与 ais 别名一致：优先 `pip show ais_bench_benchmark` 的 `Editable project location/ais_bench`，否则 `Location/ais_bench`。
目标数据目录为 `<ais_bench>/datasets/gsm8k`。通过 PYTHON 选择环境；AISBENCH_PACKAGE_DIR 或 --package-dir 可显式指定包目录。

```bash
# 安装 AISBench 后也可单独补齐
bash scripts/install_gsm8k.sh --required

# 明确指定 editable 包目录
bash scripts/install_gsm8k.sh --package-dir /vllm-workspace/vllm-ascend/benchmark/ais_bench --required
```

五个目标文件（四个 JSONL 和 LICENSE）全部一致时跳过复制。已有不同文件先备份到目标目录的 `.shell-utils-backups/<时间_编号>/` 再替换，保留用户的其他文件。
内置包损坏、校验失败或包目录无效时停止，不回退到公网下载。
请同步完整仓库：脚本位于 `scripts/`，数据资源位于同级 `datasets/`。`create_container.sh` 会同步所需资源到容器共享目录；该运行目录的平铺形式也受支持。

## GSM8K 精度 / 性能测试：自动读取服务模型

从仓库根目录运行，通常只需提供 Attention API 端口：

```bash
bash scripts/aisbench_gsm8k.sh accuracy 18000

# 不传端口：探测本地 18000、8000 及同网络命名空间内 vLLM 进程声明的端口
bash scripts/aisbench_gsm8k.sh accuracy

# 先准备配置、数据和结果目录，不启动评测
bash scripts/aisbench_gsm8k.sh accuracy 18000 --prepare-only

# 远端服务或多个服务时显式选择
bash scripts/aisbench_gsm8k.sh accuracy --host 141.61.133.126 --port 18000

# 一个服务返回多个模型时选择模型；路径仅在自动读取失败时才需要手填
bash scripts/aisbench_gsm8k.sh accuracy 18000 --model DeepSeek-V4.1-Flash
bash scripts/aisbench_gsm8k.sh accuracy 18000 --model-path /mnt/share/weight/DeepSeek-V4.1-Flash
```

脚本先访问 `/v1/models`，用所选条目的 `id` 作为服务模型名，优先用 vLLM 返回的 `root` 作为权重 / tokenizer 目录。
`root` 是 vLLM 提供的信息，不保证所有 OpenAI 兼容服务都有；若 `id` 本身是本机可用绝对目录，也可直接使用。
接口没有给出本机可用路径时，仅在本地同网络 / 挂载命名空间内，通过 ss 的监听 PID 和父进程确认后，从 vLLM 启动参数读取路径。
不按模型目录名猜服务名，不从其他端口或其他容器的进程随意取路径。多个服务或模型必须通过 --port / --model 明确选择。
远端路径在评测机器不可见时，必须用 --model-path 指定本机可读的权重 / tokenizer 目录。
自动发现先于 AISBench 安装、别名和配置修改执行；失败时不会先改模型配置。

确定服务后，继续按 pip show 规则定位当前 Python 的 AISBench 包，修改：

```text
<ais_bench>/benchmark/configs/models/vllm_api/vllm_api_general_chat.py
```

默认设置为 `max_out_len=2048`、`batch_size=128`、`generation_kwargs.ignore_eos=False`，并同步 path、model、host_ip、host_port、stream=False 和 url=""。
保留当前安装版本的 VLLMCustomAPIChat 类型、imports、温度和后处理器；配置有变化时先备份，再原子替换，一致时不重复备份。
实际评测使用 `--models vllm_api_general_chat`。accuracy 和 perf 都保持 ignore_eos=False，允许正常 EOS；性能输出长度因此可能不足 2048，固定长度负载请用 synthetic 测试。
可用 --max-out-len 显式调整输出预算；服务端 max-model-len 仍须容纳输入与输出总长度。发现 finish_reason=length 时应先检查是否截断。
旧位置参数仍兼容：`accuracy|perf 模型路径 模型名 端口 [输出长度]`，未传输出长度时默认 2048。

若服务需要鉴权，通过 OPENAI_API_KEY 环境变量提供。发现阶段通过 curl stdin 传递请求头，不把 Key 放入命令参数；配置只写环境变量读取表达式，不保存 Key 原文。
结果目录额外保存 `service_info.json`，记录实际端点、模型名、权重路径和来源，方便确认测的是哪个服务。

自动发现由同目录 `scripts/discover_vllm_model.py` 辅助脚本实现，仅使用标准库和 curl；单独复制时要和 aisbench_gsm8k.sh 放在一起。
