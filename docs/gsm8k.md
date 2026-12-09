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
