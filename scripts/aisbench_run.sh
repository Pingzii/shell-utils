#!/usr/bin/env bash
# 用途：运行非流式GSM8K精度和流式synthetic性能测试，自动发现服务模型。
# 执行位置：能访问 Attention API 的测试环境；命令从仓库根目录执行。
# 前提：Python 3、curl、可用服务和本机可读的 tokenizer/权重目录；首次安装需网络。
# 使用示例：
#   bash scripts/aisbench_run.sh accuracy --port 18000
#   bash scripts/aisbench_run.sh accuracy --port 18000 --max-out-len 4096
#   bash scripts/aisbench_run.sh perf --port 18000 --input-len 4096 --output-len 512 --concurrency 32 --request-count 128
#   bash scripts/aisbench_run.sh perf --port 18000 --prepare-only
#   bash scripts/aisbench_run.sh perf /mnt/share/weight/DeepSeek-V4-Flash DeepSeek-V4-Flash 18000 4096 512 32 128
# --prepare-only 只跳过正式测试，仍访问服务、可能安装 AISBench、改共享配置和 .bashrc。
# accuracy 默认输出2048；perf 默认输入16384/输出1024/并发128/请求128。
# A/F 默认上下文18432（18K）；默认性能负载目标输入+输出为17408，仍需核实实际 token/模板开销。
# 输出：outputs/aisbench_<模式>_<时间>_<PID>/（可用 AISBENCH_WORK_DIR 覆盖）。
# 会修改当前安装的 AISBench 配置、备份原文件；同一安装不要并行运行配置写入。
#
set -euo pipefail

# 统一精度 / 性能入口，自动发现服务模型：
#   bash scripts/aisbench_run.sh accuracy
#   bash scripts/aisbench_run.sh perf
# accuracy: GSM8K，输出预算默认2048，并发默认128，可用--concurrency或CONCURRENCY覆盖。
# perf: synthetic_gen，默认输入16384 / 输出1024 / 请求128 / 并发128。
# accuracy 使用 ignore_eos=False；perf 使用 ignore_eos=True，避免 EOS 提前结束。
# 默认从当前服务自动发现端口、模型名和路径；显式端口仍可覆盖。
# 支持 --prepare-only；旧的模型路径 / 模型名 / 端口位置参数仍可使用。

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODE=accuracy
HOST_IP="${HOST_IP:-127.0.0.1}"
HOST_PORT=""
MODEL_PATH=""
MODEL_NAME=""
MAX_OUT_LEN="${MAX_OUT_LEN:-2048}"
INPUT_LEN=16384
OUTPUT_LEN=1024
REQUEST_COUNT=128
CONCURRENCY="${CONCURRENCY:-128}"
CONTEXT_LIMIT=""
PERF_OPTIONS=0
PREPARE_ONLY=0
PYTHON="${PYTHON:-python3}"
BENCHMARK_DIR="${BENCHMARK_DIR:-$PWD/benchmark}"

usage() {
    echo "用法：bash $0 [accuracy|perf] [端口] [--host HOST] [--port PORT] [--model NAME] [--model-path DIR] [--max-out-len N] [--concurrency N] [--context-limit N] [--prepare-only]"
    echo "端口默认自动发现；多个服务时再用 --port 选择。"
    echo "性能参数：--input-len N --output-len N --request-count N --concurrency N（默认16384/1024/128/128）"
    echo "兼容：bash $0 accuracy|perf 模型路径 模型名 端口 [输出长度]"
    echo "性能兼容：bash $0 perf 模型路径 模型名 端口 输入长度 输出长度 并发数 请求数"
    echo "省略模式时，完整的 7 位置参数自动选择 perf；命名参数可在其后覆盖。"
}
need_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
        echo "[ERROR] $1 缺少参数值。" >&2
        exit 2
    fi
}
MODE_EXPLICIT=0
if [[ "${1:-}" == accuracy || "${1:-}" == perf ]]; then MODE="$1"; MODE_EXPLICIT=1; shift; fi
if [[ $# -gt 0 && "$1" != --* && "$1" != -h ]]; then
    if [[ "$1" =~ ^[0-9]+$ ]]; then
        HOST_PORT="$1"; shift
    elif [[ $# -ge 3 && "$2" != --* && "$3" != --* ]]; then
        MODEL_PATH="$1"; MODEL_NAME="$2"; HOST_PORT="$3"; shift 3
        if [[ $# -ge 4 && "$1" != -* && "$2" != -* && "$3" != -* && "$4" != -* ]]; then
            # 旧 synthetic 7 位置参数：路径、模型、端口、输入、输出、并发、请求数。
            if [[ "$MODE" != perf && "$MODE_EXPLICIT" == 1 ]]; then
                echo '[ERROR] 7 位置参数仅用于 perf，不能与 accuracy 一起使用。' >&2
                exit 2
            fi
            MODE=perf
            INPUT_LEN="$1"; OUTPUT_LEN="$2"; CONCURRENCY="$3"; REQUEST_COUNT="$4"
            PERF_OPTIONS=1
            shift 4
        elif [[ $# -gt 0 && "$1" != --* ]]; then
            MAX_OUT_LEN="$1"; OUTPUT_LEN="$1"; shift
        fi
    else
        usage >&2; exit 2
    fi
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        --host) need_value "$@"; HOST_IP="$2"; shift 2 ;;
        --port) need_value "$@"; HOST_PORT="$2"; shift 2 ;;
        --model) need_value "$@"; MODEL_NAME="$2"; shift 2 ;;
        --model-path) need_value "$@"; MODEL_PATH="$2"; shift 2 ;;
        --max-out-len) need_value "$@"; MAX_OUT_LEN="$2"; OUTPUT_LEN="$2"; shift 2 ;;
        --input-len) need_value "$@"; INPUT_LEN="$2"; PERF_OPTIONS=1; shift 2 ;;
        --output-len) need_value "$@"; OUTPUT_LEN="$2"; PERF_OPTIONS=1; shift 2 ;;
        --request-count) need_value "$@"; REQUEST_COUNT="$2"; PERF_OPTIONS=1; shift 2 ;;
        --concurrency) need_value "$@"; CONCURRENCY="$2"; shift 2 ;;
        --context-limit) need_value "$@"; CONTEXT_LIMIT="$2"; shift 2 ;;
        --prepare-only) PREPARE_ONLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数：$1" >&2; usage >&2; exit 2 ;;
    esac
done
if [[ -n "$HOST_PORT" ]]; then
    if [[ ! "$HOST_PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$HOST_PORT < 1 || 10#$HOST_PORT > 65535 )); then
        echo '[ERROR] 端口必须是 1～65535。' >&2
        exit 2
    fi
    HOST_PORT=$((10#$HOST_PORT))
fi
if [[ "$MODE" == accuracy && "$PERF_OPTIONS" -eq 1 ]]; then
    echo "[ERROR] --input-len / --output-len / --request-count 只用于 perf。" >&2
    exit 2
fi
if [[ "$MODE" == perf ]]; then
    MAX_OUT_LEN="$OUTPUT_LEN"
    DATASET_NAME=synthetic_gen
else
    DATASET_NAME=gsm8k_gen_0_shot_cot_chat_prompt
fi
for value in "$INPUT_LEN" "$OUTPUT_LEN" "$REQUEST_COUNT" "$CONCURRENCY"; do
    if [[ ! "$value" =~ ^[1-9][0-9]*$ ]]; then
        echo "[ERROR] 输入长度、输出长度、请求数和并发数必须是正整数。" >&2
        exit 2
    fi
done
if [[ "$MODE" == perf ]]; then
    for value in "$INPUT_LEN" "$OUTPUT_LEN" "$REQUEST_COUNT"; do
        if (( ${#value} > 7 )) || (( value > 1048576 )); then
            echo "[ERROR] synthetic 输入长度、输出长度和请求数不能超过 1048576。" >&2
            exit 2
        fi
    done
fi
if [[ ! "$MAX_OUT_LEN" =~ ^[1-9][0-9]*$ ]]; then
    echo '[ERROR] 输出长度必须是正整数。' >&2
    exit 2
fi
if [[ -n "$CONTEXT_LIMIT" && ! "$CONTEXT_LIMIT" =~ ^[1-9][0-9]{0,8}$ ]]; then
    echo '[ERROR] --context-limit 必须是已核实服务端上下文的正整数。' >&2
    exit 2
fi
command -v "$PYTHON" >/dev/null 2>&1 || { echo "[ERROR] 未找到 $PYTHON" >&2; exit 1; }

# 先发现实际服务，再安装/改写 AISBench；不沿用可能过期的配置模型名。
DISCOVERY_ARGS=(--host "$HOST_IP")
[[ -z "$HOST_PORT" ]] || DISCOVERY_ARGS+=(--port "$HOST_PORT")
[[ -z "$MODEL_NAME" ]] || DISCOVERY_ARGS+=(--model "$MODEL_NAME")
[[ -z "$MODEL_PATH" ]] || DISCOVERY_ARGS+=(--model-path "$MODEL_PATH")
SERVICE_INFO="$("$PYTHON" "$SCRIPT_DIR/discover_vllm_model.py" "${DISCOVERY_ARGS[@]}")"
if [[ "$MODE" == perf ]]; then
    CONTEXT_LIMIT="$("$PYTHON" -c '
import json, sys
service = json.load(sys.stdin)
observed = service.get("max_model_len")
limits = [observed] if type(observed) is int and observed > 0 else []
if sys.argv[3]:
    limits.append(int(sys.argv[3]))
if not limits:
    raise SystemExit("[ERROR] 服务未返回有效max_model_len；请从实际启动配置核对后提供--context-limit。")
limit = min(limits)
if int(sys.argv[1]) + int(sys.argv[2]) >= limit:
    raise SystemExit("[ERROR] 名义ISL+OSL必须小于已核实的context limit，并为实际tokenizer/chat template预留空间。")
print(limit)
' "$INPUT_LEN" "$OUTPUT_LEN" "$CONTEXT_LIMIT" <<< "$SERVICE_INFO")"
    echo "[AISBench] context limit=$CONTEXT_LIMIT；名义 ISL+OSL=$((INPUT_LEN + OUTPUT_LEN))，实际token数仍需检查。"
fi
MODEL_FIELDS="$("$PYTHON" -c '
import json, sys
data = json.load(sys.stdin)
keys = ("host", "port", "model_path", "model_name", "path_source", "port_source")
sys.stdout.buffer.write(("\n".join(str(data[key]) for key in keys) + "\n").encode("utf-8"))
' <<< "$SERVICE_INFO")"
mapfile -t RESOLVED <<< "$MODEL_FIELDS"
HOST_IP="${RESOLVED[0]}"
HOST_PORT="${RESOLVED[1]}"
MODEL_PATH="${RESOLVED[2]}"
MODEL_NAME="${RESOLVED[3]}"
echo "[AISBench] 服务：http://$HOST_IP:$HOST_PORT（端口来源：${RESOLVED[5]}）"
echo "[AISBench] 模型名：$MODEL_NAME（GET /v1/models）"
echo "[AISBench] 权重/Tokenizer 目录：$MODEL_PATH（${RESOLVED[4]}）"
WORK_DIR="${AISBENCH_WORK_DIR:-$PWD/outputs/aisbench_${MODE}_$(date +%Y%m%d_%H%M%S)_$$}"

# 查询当前 Python 环境对应的 pip，包的发行名与 import 名 ais_bench 不同。
if "$PYTHON" -m pip show ais_bench_benchmark >/dev/null 2>&1; then
    echo "[AISBench] pip show ais_bench_benchmark：已安装，跳过 clone 和 pip install"
else
    if [[ ! -d "$BENCHMARK_DIR/.git" ]]; then
        git clone https://gitee.com/aisbench/benchmark.git "$BENCHMARK_DIR"
    fi

    "$PYTHON" -m pip install -e "$BENCHMARK_DIR" --use-pep517
    "$PYTHON" -m pip install -r "$BENCHMARK_DIR/requirements/api.txt"
    "$PYTHON" -m pip install -r "$BENCHMARK_DIR/requirements/extra.txt"
fi

if ! command -v ais_bench >/dev/null 2>&1; then
    echo '[ERROR] ais_bench_benchmark 安装检查后仍找不到 ais_bench 命令，请检查当前 Python/PATH。' >&2
    exit 1
fi
# 优先 pip show 的 Editable project location/ais_bench，否则使用 Location/ais_bench。
PACKAGE_DIR="$("$PYTHON" - <<'PY'
from pathlib import Path
import subprocess
import sys

def aisbench_package_dir():
    result = subprocess.run(
        [sys.executable, "-m", "pip", "show", "ais_bench_benchmark"],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise RuntimeError("当前 Python 环境未安装 ais_bench_benchmark，请安装后重新运行")
    fields = {}
    for line in result.stdout.splitlines():
        key, separator, value = line.partition(":")
        if separator:
            fields[key.strip()] = value.strip()
    location = fields.get("Editable project location") or fields.get("Location")
    if not location:
        raise RuntimeError("pip show 未返回 Editable project location 或 Location")
    package_dir = Path(location) / "ais_bench"
    if not package_dir.is_dir():
        raise RuntimeError(f"pip show 对应的 ais_bench 目录不存在：{package_dir}")
    return package_dir

try:
    print(aisbench_package_dir())
except RuntimeError as exc:
    raise SystemExit(f"[ERROR] {exc}")
PY
)"
CONFIG_DIR="$PACKAGE_DIR/benchmark/configs/models/vllm_api"
if [[ "$MODE" == perf ]]; then
    MODEL_CONFIG_STEM=vllm_api_stream_chat
else
    MODEL_CONFIG_STEM=vllm_api_general_chat
fi
CONFIG_PATH="$CONFIG_DIR/$MODEL_CONFIG_STEM.py"
SYNTHETIC_CONFIG="$PACKAGE_DIR/datasets/synthetic/synthetic_config.py"
SYNTHETIC_DATASET="$PACKAGE_DIR/benchmark/configs/datasets/synthetic/synthetic_gen.py"
if [[ "$MODE" == perf ]] && ! "$PYTHON" -c 'from mmengine.config import Config; Config.fromfile(__import__("sys").argv[1])' "$SYNTHETIC_DATASET"; then
    echo '[ERROR] AISBench synthetic config dependency check failed before modifying benchmark configs.' >&2
    echo '[HINT] If the traceback names pkg_resources, this mmengine needs an older setuptools (e.g. setuptools<81) or a compatible mmengine update.' >&2
    echo '[HINT] Repair the dedicated benchmark environment, then rerun; no packages were automatically downgraded.' >&2
    exit 1
fi
if [[ ! -f "$CONFIG_PATH" ]]; then
    echo "[ERROR] 当前安装中未找到模型配置：$CONFIG_PATH" >&2
    exit 1
fi
echo "[AISBench] 模型配置：$CONFIG_PATH（mode=$MODE）"
if [[ "$MODE" == perf ]]; then
    # 确认 synthetic_gen 实际读取用户指定的旧布局配置，避免写了却不生效。
    "$PYTHON" - "$SYNTHETIC_DATASET" <<'PY'
import ast
from pathlib import Path
import sys
path = Path(sys.argv[1])
if not path.is_file():
    raise SystemExit(f"[ERROR] 当前安装缺少 synthetic_gen 数据集配置：{path}")
tree = ast.parse(path.read_bytes())
if not any(isinstance(node, ast.ImportFrom)
           and node.module == "ais_bench.datasets.synthetic.synthetic_config"
           and any(alias.name == "synthetic_config" for alias in node.names)
           for node in ast.walk(tree)):
    raise SystemExit("[ERROR] 当前 synthetic_gen 未引用 datasets/synthetic/synthetic_config.py；停止以避免配置未生效")
PY
fi
# 现有容器无需重新初始化：按实际安装路径新增/更新别名，重复运行不追加重复定义。
# AISBENCH_BASHRC 可显式指定目标文件，默认是当前容器用户的 ~/.bashrc。
"$PYTHON" - "${AISBENCH_BASHRC:-$HOME/.bashrc}" "$PACKAGE_DIR" "$CONFIG_DIR" <<'PY'
from datetime import datetime
from pathlib import Path
import re
import shlex
import shutil
import sys

bashrc = Path(sys.argv[1])
original = bashrc.read_text(encoding="utf-8") if bashrc.exists() else ""
content = original
missing = []
for name, directory in (("ais", sys.argv[2]), ("ais_vllm_api", sys.argv[3])):
    definition = f"alias {name}=" + shlex.quote("cd -- " + shlex.quote(directory))
    pattern = re.compile(r"^([ \t]*)alias[ \t]+" + re.escape(name) + r"=.*$", re.MULTILINE)
    if pattern.search(content):
        content = pattern.sub(lambda match: match.group(1) + definition, content)
    else:
        missing.append(definition)
if missing:
    if content and not content.endswith("\n"):
        content += "\n"
    content += "\n# AISBench directory aliases\n" + "\n".join(missing) + "\n"
if content != original:
    bashrc.parent.mkdir(parents=True, exist_ok=True)
    if bashrc.exists():
        backup = bashrc.with_name(bashrc.name + ".bak.aisbench." + datetime.now().strftime("%Y%m%d_%H%M%S_%f"))
        shutil.copy2(bashrc, backup)
        print("[AISBench] .bashrc 备份：", backup)
    bashrc.write_text(content, encoding="utf-8")
print("[AISBench] 路径别名已同步：", bashrc)
print("[AISBench] 执行 source " + shlex.quote(str(bashrc)) + " 后，输入 ais 或 ais_vllm_api 跳转（不是 cd ais）。")
PY

mkdir -p "$WORK_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd -P)"
printf '%s\n' "$SERVICE_INFO" > "$WORK_DIR/service_info.json"
cd "$CONFIG_DIR"
echo "[AISBench] 当前目录：$PWD"
echo "[AISBench] 使用配置：$CONFIG_PATH"
echo '[WARN] 使用已有 AISBench 时，普通安装应修改 site-packages 中的模型配置，以这里打印的“使用配置”绝对路径为准。'
echo '[WARN] 不要修改个人目录里另行下载、但未被当前环境使用的 benchmark/ais_bench 配置；修改那份不会生效。'
echo '[INFO] 如果是 pip install -e 的 editable 安装，实际配置可能位于源码目录，仍以这里打印的路径为准。'
echo "[AISBench] 结果目录：$WORK_DIR"
echo '[WARN] 这是当前安装的共享模型配置，请勿并行运行其他会改写它的测试脚本。'

echo "[AISBench] 模式=$MODE 数据集=$DATASET_NAME"
if [[ "$MODE" == accuracy ]]; then
    # 精度模式使用仓库内置 GSM8K，性能模式不依赖 GSM8K 数据。
    bash "$SCRIPT_DIR/install_gsm8k.sh" --required --package-dir "$PACKAGE_DIR"
else
    "$PYTHON" - "$SYNTHETIC_CONFIG" "$INPUT_LEN" "$OUTPUT_LEN" "$REQUEST_COUNT" "$WORK_DIR" <<'PY'
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

path, input_len, output_len, request_count, work_dir = sys.argv[1:]
path = Path(path)
config = {
    "Type": "string",
    "RequestCount": int(request_count),
    "StringConfig": {
        "Input": {"Method": "uniform", "Params": {"MinValue": int(input_len), "MaxValue": int(input_len)}},
        "Output": {"Method": "uniform", "Params": {"MinValue": int(output_len), "MaxValue": int(output_len)}},
    },
}
content = ("synthetic_config = " + json.dumps(config, indent=4) + "\n").encode("utf-8")
compile(content, str(path), "exec")
original = path.read_bytes() if path.exists() else None
if content != original:
    path.parent.mkdir(parents=True, exist_ok=True)
    if original is not None:
        backup = path.with_name(path.name + ".bak." + datetime.now().strftime("%Y%m%d_%H%M%S_%f"))
        shutil.copy2(path, backup)
        print("[AISBench] 原合成数据配置备份：", backup)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".synthetic-config-", delete=False) as target:
            temporary = Path(target.name)
            target.write(content)
        os.chmod(temporary, path.stat().st_mode & 0o777 if path.exists() else 0o644)
        os.replace(temporary, path)
    finally:
        if temporary is not None and temporary.exists():
            temporary.unlink()
else:
    print("[AISBench] 合成数据配置已一致，无需重复修改")
shutil.copy2(path, Path(work_dir) / "synthetic_config.py")
print("[AISBench] synthetic_config.py：", path)
print("[AISBench] 合成数据配置：", json.dumps(config, ensure_ascii=False))
PY
    echo "[AISBench] 性能场景：ISL=$INPUT_LEN OSL=$OUTPUT_LEN 请求数=$REQUEST_COUNT 并发=$CONCURRENCY"
    echo '[INFO] string 输入长度为合成数据配置值；实际 InputTokens 包含 tokenizer / chat template 开销，以结果报告为准。'
fi

# 只更新测试关键字段，保留实际安装版本的 imports、模型类型及其他配置。
# 精度允许正常 EOS；性能忽略 EOS，以请求的目标输出长度测量。
"$PYTHON" - "$CONFIG_PATH" "$MODEL_PATH" "$MODEL_NAME" "$HOST_IP" "$HOST_PORT" "$MAX_OUT_LEN" "$CONCURRENCY" "$MODE" <<'PY'
import ast
from datetime import datetime
import os
import pathlib
import tempfile
import shutil
import sys

config_path, model_path, model_name, host_ip, host_port, output_len, concurrency, mode = sys.argv[1:]
config_path = pathlib.Path(config_path)
source = config_path.read_bytes()
original = source
tree = ast.parse(source)
assignments = [
    node for node in tree.body
    if isinstance(node, ast.Assign)
    and any(isinstance(target, ast.Name) and target.id == "models" for target in node.targets)
]
if len(assignments) != 1 or not isinstance(assignments[0].value, ast.List) or len(assignments[0].value.elts) != 1:
    raise SystemExit("[ERROR] 模型配置不是单模型 models=[dict(...)]，停止修改，请先检查配置")
model_node = assignments[0].value.elts[0]
offsets = [0]
for line in source.splitlines(keepends=True):
    offsets.append(offsets[-1] + len(line))
edits = []

def fields(node):
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "dict" and not node.args and all(kw.arg for kw in node.keywords):
        return {kw.arg: kw.value for kw in node.keywords}
    if isinstance(node, ast.Dict) and all(isinstance(key, ast.Constant) and isinstance(key.value, str) for key in node.keys):
        return {key.value: value for key, value in zip(node.keys, node.values)}
    raise SystemExit("[ERROR] 配置不是直接的 dict(...) 或 {...}，停止修改")

def set_field(node, key, value, expression=False):
    rendered = value if expression else repr(value)
    existing = fields(node).get(key)
    if existing is not None:
        start = offsets[existing.lineno - 1] + existing.col_offset
        end = offsets[existing.end_lineno - 1] + existing.end_col_offset
        edits.append((start, end, rendered.encode("utf-8")))
    else:
        start = offsets[node.lineno - 1] + node.col_offset
        if isinstance(node, ast.Dict):
            position = start + 1
            addition = f"{key!r}: {rendered}, "
        else:
            position = source.index(b"(", start) + 1
            addition = f"{key}={rendered}, "
        edits.append((position, position, addition.encode("utf-8")))

stream_flag = mode == "perf"
updates = dict(path=model_path, model=model_name, host_ip=host_ip, host_port=int(host_port),
               max_out_len=int(output_len), batch_size=int(concurrency), stream=stream_flag, url="")
if mode == "perf":
    updates["request_rate"] = 0
for key, value in updates.items():
    set_field(model_node, key, value)
if os.environ.get("OPENAI_API_KEY"):
    set_field(model_node, "api_key", "__import__('os').environ.get('OPENAI_API_KEY', '')", expression=True)
generation = fields(model_node).get("generation_kwargs")
ignore_eos = mode == "perf"
if generation is None:
    set_field(model_node, "generation_kwargs", {"ignore_eos": ignore_eos})
else:
    set_field(generation, "ignore_eos", ignore_eos)
for start, end, replacement in sorted(edits, key=lambda edit: (edit[0], edit[1]), reverse=True):
    source = source[:start] + replacement + source[end:]
compile(source, str(config_path), "exec")
if source != original:
    backup = config_path.with_name(config_path.name + ".bak." + datetime.now().strftime("%Y%m%d_%H%M%S_%f"))
    shutil.copy2(config_path, backup)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=config_path.parent, prefix=".gsm8k-config-", delete=False) as target:
            temporary = pathlib.Path(target.name)
            target.write(source)
        os.chmod(temporary, config_path.stat().st_mode & 0o777)
        os.replace(temporary, config_path)
    finally:
        if temporary is not None and temporary.exists():
            temporary.unlink()
    print("[AISBench] 原模型配置备份：", backup)
else:
    print("[AISBench] 模型配置已一致，无需重复修改")
print("[AISBench] 已确认配置：", updates, "ignore_eos=", ignore_eos)
PY

# Keep the effective model configuration alongside the synthetic/service snapshots.
# Runtime credentials stay out of the archived copy; hash the actual source too.
"$PYTHON" - "$CONFIG_PATH" "$WORK_DIR" "$MODE" "$INPUT_LEN" "$MAX_OUT_LEN" "$CONCURRENCY" "$REQUEST_COUNT" "$CONTEXT_LIMIT" <<'PY'
import ast
import hashlib
import json
from pathlib import Path
import sys

path, output, mode = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
source = path.read_bytes()
offsets = [0]
for line in source.splitlines(keepends=True):
    offsets.append(offsets[-1] + len(line))
edits = []
sensitive = {'api_key', 'password', 'token', 'api_token', 'access_token', 'authorization', 'secret_key'}
for node in ast.walk(ast.parse(source)):
    values = []
    if isinstance(node, ast.keyword) and node.arg and node.arg.lower() in sensitive:
        values.append(node.value)
    if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id.lower() in sensitive for target in node.targets):
        values.append(node.value)
    if isinstance(node, ast.Dict):
        values.extend(value for key, value in zip(node.keys, node.values)
                      if isinstance(key, ast.Constant) and isinstance(key.value, str) and key.value.lower() in sensitive)
    for value in values:
        if isinstance(value, ast.Constant) and isinstance(value.value, str) and value.value:
            edits.append((offsets[value.lineno - 1] + value.col_offset,
                          offsets[value.end_lineno - 1] + value.end_col_offset))
snapshot = source
for start, end in sorted(set(edits), reverse=True):
    snapshot = snapshot[:start] + b"'<redacted>'" + snapshot[end:]
(output / path.name).write_bytes(snapshot)
metadata = dict(mode=mode, model_config=str(path), model_config_stem=path.stem,
                streaming_requested=mode == 'perf', credentials_redacted=bool(edits),
                input_len_requested=int(sys.argv[4]) if mode == 'perf' else None,
                output_len_requested=int(sys.argv[5]),
                global_concurrency=int(sys.argv[6]),
                request_count=int(sys.argv[7]) if mode == 'perf' else None,
                context_limit=int(sys.argv[8]) if sys.argv[8] else None,
                source_sha256=hashlib.sha256(source).hexdigest(),
                snapshot_sha256=hashlib.sha256(snapshot).hexdigest())
(output / 'benchmark-config.json').write_text(json.dumps(metadata, indent=2) + '\n', encoding='utf-8')
PY

echo "[WARN] AISBench max_out_len=$MAX_OUT_LEN，batch_size=$CONCURRENCY；AFD 请求应发到 Attention 端口 $HOST_PORT。"
echo '[WARN] 框架侧若设置独立输出上限，应大于本次输出长度，建议留余量。'
echo '[WARN] 请检查框架模型启动脚本的 --max-model-len（最大上下文长度）：必须大于 Lin + Lout，并给 chat template 和特殊 token 预留足够余量。'
if [[ "$MODE" == perf ]]; then
    echo "[WARN] 本次性能配置：Lin=$INPUT_LEN，Lout=$OUTPUT_LEN，Lin + Lout=$((INPUT_LEN + OUTPUT_LEN)) tokens；请在此基础上额外预留模板开销。"
fi
if [[ "$MODE" == accuracy ]]; then
    echo '[WARN] 精度测试 ignore_eos=False；输出预算需覆盖推理/思考和最终答案。'
    echo '[WARN] 如果出现 finish_reason=length 或回答被截断，应先增大测试/服务端长度限制再重测，不能直接判为模型精度下降。'
else
    echo '[AISBench] synthetic_gen 性能测试 ignore_eos=True，忽略 EOS，按目标输出长度请求。'
fi

COMMAND=(
    ais_bench
    --models "$MODEL_CONFIG_STEM"
    --datasets "$DATASET_NAME"
    -w "$WORK_DIR"
    --debug
)

if [[ "$MODE" == "perf" ]]; then
    echo "[AISBench] 性能测试：添加 --mode perf"
    COMMAND+=(--mode perf)
else
    echo "[AISBench] 精度测试：不添加 --mode perf"
fi

if [[ "$PREPARE_ONLY" -eq 1 ]]; then
    printf '[DONE] 配置和数据已准备，未启动测试。命令：'
    printf ' %q' "${COMMAND[@]}"
    printf '\n'
    exit 0
fi
"${COMMAND[@]}"
