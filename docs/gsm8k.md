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
- `aisbench_run.sh accuracy`：安装/定位 AISBench 后，从本地数据包补齐数据，不再临时下载 OSS 数据。

目标包路径与 ais 别名一致：优先 `pip show ais_bench_benchmark` 的 `Editable project location/ais_bench`，否则 `Location/ais_bench`。
目标数据目录为 `<ais_bench>/datasets/gsm8k`。通过 PYTHON 选择环境；AISBENCH_PACKAGE_DIR 或 --package-dir 可显式指定包目录。

```bash
# 安装 AISBench 后也可单独补齐
bash scripts/install_gsm8k.sh --required

# 按当前Python定位包，再显式传入
AISBENCH_PACKAGE_DIR=$(python3 -c 'import ais_bench; from pathlib import Path; print(Path(ais_bench.__file__).parent)')
bash scripts/install_gsm8k.sh --package-dir "$AISBENCH_PACKAGE_DIR" --required
```

五个目标文件（四个 JSONL 和 LICENSE）全部一致时跳过复制。已有不同文件先备份到目标目录的 `.shell-utils-backups/<时间_编号>/` 再替换，保留用户的其他文件。
内置包损坏、校验失败或包目录无效时停止，不回退到公网下载。
请同步完整仓库：脚本位于 `scripts/`，数据资源位于同级 `datasets/`。`create_container.sh` 会同步所需资源到容器共享目录；该运行目录的平铺形式也受支持。

## 统一精度 / 性能测试入口

精度和性能都使用`scripts/aisbench_run.sh`，但修改两份独立API配置：accuracy使用`vllm_api_general_chat.py`，perf使用`vllm_api_stream_chat.py`。脚本动态定位安装目录，文件路径与`--models`共用同一注册名，缺所选配置时停止。

```bash
# 精度：GSM8K，默认输出预算2048、batch_size=128
bash scripts/aisbench_run.sh accuracy

# 性能：synthetic_gen，默认输入16384 / 输出1024 / 请求128 / 并发128
bash scripts/aisbench_run.sh perf

# 明确指定性能场景
bash scripts/aisbench_run.sh perf 18000 \
  --input-len 16384 --output-len 1024 --request-count 128 --concurrency 128

# 只准备配置和数据，不启动评测
bash scripts/aisbench_run.sh perf 18000 --prepare-only
```

性能模式自动更新实际安装目录下的文件：

```text
<ais_bench>/datasets/synthetic/synthetic_config.py
```

默认内容为：

```python
synthetic_config = {
    "Type": "string",
    "RequestCount": 128,
    "StringConfig": {
        "Input": {"Method": "uniform", "Params": {"MinValue": 16384, "MaxValue": 16384}},
        "Output": {"Method": "uniform", "Params": {"MinValue": 1024, "MaxValue": 1024}},
    },
}
```

脚本确认 `synthetic_gen.py` 确实导入该配置后才修改，避免写入没有被实际使用的旧配置。
已有不同配置先备份，再原子替换；相同配置不重复备份。结果目录保存一份 `synthetic_config.py` 快照。
当前模式和数据集、自动识别的服务端口及来源、实际配置绝对路径、ISL/OSL、请求数、并发数及最终模型配置都会打印。

| 模式 | 数据集 | 模型 max_out_len | batch_size |
| --- | --- | --- | --- |
| accuracy | gsm8k_gen_0_shot_cot_chat_prompt | 默认2048，可用 --max-out-len 调整 | --concurrency，默认128 |
| perf | synthetic_gen | 与 --output-len 一致，默认1024 | --concurrency，默认128 |

精度保持`stream=False`、`ignore_eos=False`，允许正常EOS；性能使用`stream=True`、`ignore_eos=True`、`request_rate=0`。两种模式各自保留安装版本的模型类型和imports，不相互覆盖。性能输出1024是目标长度，实际OutputTokens须从结果核对。
`Type=string` 的输入长度是合成数据配置值，经过 tokenizer 和 chat template 后实际 InputTokens 可能不同，以性能报告为准。
默认性能场景为 16K 输入 / 1K 输出（16384 / 1024），请求数和并发数均为128。仓库 A/F 启动脚本默认 MAX_MODEL_LEN=18432（18K tokens）；目标输入与输出之和为17408，剩余1024 tokens。实际输入还受 tokenizer / chat template 影响，服务端 max-model-len 必须容纳实际输入和目标输出；预算不足时，通过 MAX_MODEL_LEN 同时调整 A/F 两端。
脚本在启动评测前（含 `--prepare-only`）打印提醒：框架模型启动脚本中的 `--max-model-len`（最大上下文长度）必须大于 Lin + Lout，并为 chat template 和特殊 token 预留足够余量。性能模式会按实际参数打印 Lin、Lout 及两者之和，默认是 `16384 + 1024 = 17408` tokens；调整输入或输出参数后，提醒中的数值同步更新。
perf在安装/改配置前检查API声明的context；缺少该信息须传已核实的`--context-limit`，显式值不能提高API上限。结果目录保存生效模型配置的脱敏副本及benchmark-config.json；accuracy预算独立记录，不使用性能OSL或synthetic请求数冒充精度参数。
需要可比较的TTFT/TPOT时，按[性能协议](performance-protocol.md)取得真实SSE与服务归属证据，并核对原生报告的单位、成功数、实际长度。此类synthetic实验显式关闭双方prefix caching；多拓扑/并发矩阵使用独立profile。
若输出被截断，应先检查预算，不能直接判为模型精度下降。

## 输入参数与服务自动发现

- `accuracy|perf`：默认accuracy。
- 端口或 `--port`：默认省略。从同网络命名空间内 vLLM API 进程的实际 TCP 监听信息和启动参数发现候选端口，并兼容探测18000、8000；再用 `/v1/models` 验证。进程已改名为 `VLLM::APIServer` 时也可通过监听PID定位自定义端口。多个可用服务须明确选择，`--port` 仅作为覆盖选项。
- `--host`：默认127.0.0.1。
- `--model`：服务有多个模型时选择模型名。
- `--model-path`：自动读取不到本机可用目录时，指定本机权重/tokenizer目录。
- `--max-out-len`：精度模式的输出预算；性能模式也可作为 --output-len 的兼容写法。
- `--input-len`、`--output-len`、`--request-count`：仅用于perf；`--concurrency`用于两种模式。
- `--context-limit`：perf服务context的显式核实值，API有上限时取两者较小值。
- `--prepare-only`：完成相应模式的配置和数据准备后退出。
- `--help`：打印用法。

服务发现先于配置修改执行。先访问 `/v1/models`，用所选条目的 `id` 作为服务模型名，优先用 vLLM 返回的 `root` 作为本机权重/tokenizer目录。
接口缺少可用目录时，仅通过当前网络命名空间中的监听PID和启动参数回退；其他挂载命名空间的路径不会直接当作本机路径。
远端目录在评测机器不可见时，用 --model-path 映射到本机目录。多个服务或模型时不任意取第一项。
可用 OPENAI_API_KEY 环境变量提供鉴权，配置中不写 Key 原文。结果目录的 service_info.json 记录实际服务、模型、路径和来源。

保留当前安装版本的模型类型、imports、温度和后处理器；只更新必要参数。有变化时备份并原子替换配置。
这些配置属于当前安装的共享配置，禁止并行运行会改写同一配置的其他测试。

## 旧入口兼容

统一使用 `aisbench_run.sh accuracy` 或 `aisbench_run.sh perf`；旧 synthetic 的 7 位置参数已并入 perf 入口。
原有 GSM8K 位置参数 `accuracy|perf 模型路径 模型名 端口 [输出长度]` 仍可用，但 perf 现为合成数据性能场景。
原 synthetic 的七个位置参数 `模型路径 模型名 端口 输入长度 输出长度 并发数 请求数` 也继续兼容。

单独复制时，主脚本、discover_vllm_model.py 和 install_gsm8k.sh 应在同一目录；精度模式还需要同级/上级 datasets/ 中的内置 GSM8K 资源。
