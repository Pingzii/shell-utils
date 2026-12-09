#!/usr/bin/env bash
set -euo pipefail

# 默认精度测试，自动探测服务模型名和权重路径：
#   bash scripts/aisbench_gsm8k.sh accuracy 18000
#   bash scripts/aisbench_gsm8k.sh accuracy --port 18000
# 省略端口时仅在发现唯一服务后继续；多个服务/模型须用 --port / --model 选择。
# 配置固定使用 vllm_api_general_chat.py，默认 max_out_len=2048、batch_size=128、
# ignore_eos=False；accuracy 和 perf 均允许模型正常 EOS。
# 兼容旧位置参数：accuracy|perf 模型路径 模型名 端口 [输出长度]。

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODE=accuracy
HOST_IP="${HOST_IP:-127.0.0.1}"
HOST_PORT=""
MODEL_PATH=""
MODEL_NAME=""
MAX_OUT_LEN="${MAX_OUT_LEN:-2048}"
PREPARE_ONLY=0
PYTHON="${PYTHON:-python3}"
BENCHMARK_DIR="${BENCHMARK_DIR:-$PWD/benchmark}"

usage() {
    echo "用法：bash $0 [accuracy|perf] [端口] [--host HOST] [--port PORT] [--model NAME] [--model-path DIR] [--max-out-len N] [--prepare-only]"
    echo "兼容：bash $0 accuracy|perf 模型路径 模型名 端口 [输出长度]"
}
need_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
        echo "[ERROR] $1 缺少参数值。" >&2
        exit 2
    fi
}
if [[ "${1:-}" == accuracy || "${1:-}" == perf ]]; then MODE="$1"; shift; fi
if [[ $# -gt 0 && "$1" != --* && "$1" != -h ]]; then
    if [[ "$1" =~ ^[0-9]+$ ]]; then
        HOST_PORT="$1"; shift
    elif [[ $# -ge 3 && "$2" != --* && "$3" != --* ]]; then
        MODEL_PATH="$1"; MODEL_NAME="$2"; HOST_PORT="$3"; shift 3
        if [[ $# -gt 0 && "$1" != --* ]]; then MAX_OUT_LEN="$1"; shift; fi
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
        --max-out-len) need_value "$@"; MAX_OUT_LEN="$2"; shift 2 ;;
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
if [[ ! "$MAX_OUT_LEN" =~ ^[1-9][0-9]*$ ]]; then
    echo '[ERROR] 输出长度必须是正整数。' >&2
    exit 2
fi
command -v "$PYTHON" >/dev/null 2>&1 || { echo "[ERROR] 未找到 $PYTHON" >&2; exit 1; }

# 先发现实际服务，再安装/改写 AISBench；不沿用可能过期的配置模型名。
DISCOVERY_ARGS=(--host "$HOST_IP")
[[ -z "$HOST_PORT" ]] || DISCOVERY_ARGS+=(--port "$HOST_PORT")
[[ -z "$MODEL_NAME" ]] || DISCOVERY_ARGS+=(--model "$MODEL_NAME")
[[ -z "$MODEL_PATH" ]] || DISCOVERY_ARGS+=(--model-path "$MODEL_PATH")
SERVICE_INFO="$("$PYTHON" "$SCRIPT_DIR/discover_vllm_model.py" "${DISCOVERY_ARGS[@]}")"
MODEL_FIELDS="$("$PYTHON" -c '
import json, sys
data = json.load(sys.stdin)
keys = ("host", "port", "model_path", "model_name", "path_source")
sys.stdout.buffer.write(("\n".join(str(data[key]) for key in keys) + "\n").encode("utf-8"))
' <<< "$SERVICE_INFO")"
mapfile -t RESOLVED <<< "$MODEL_FIELDS"
HOST_IP="${RESOLVED[0]}"
HOST_PORT="${RESOLVED[1]}"
MODEL_PATH="${RESOLVED[2]}"
MODEL_NAME="${RESOLVED[3]}"
echo "[AISBench] 服务：http://$HOST_IP:$HOST_PORT"
echo "[AISBench] 模型名：$MODEL_NAME（GET /v1/models）"
echo "[AISBench] 权重/Tokenizer 目录：$MODEL_PATH（${RESOLVED[4]}）"
WORK_DIR="${AISBENCH_WORK_DIR:-$PWD/outputs/gsm8k_${MODE}_$(date +%Y%m%d_%H%M%S)_$$}"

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
CONFIG_PATH="$CONFIG_DIR/vllm_api_general_chat.py"
GSM8K_DIR="$PACKAGE_DIR/datasets/gsm8k"
if [[ ! -f "$CONFIG_PATH" ]]; then
    echo "[ERROR] 当前安装中未找到模型配置：$CONFIG_PATH" >&2
    exit 1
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

# 从仓库内置数据包部署，避免在绿区临时联网下载 GSM8K。
bash "$SCRIPT_DIR/install_gsm8k.sh" --required --package-dir "$PACKAGE_DIR"

# 只更新测试关键字段，保留实际安装版本的 imports、模型类型及其他配置。
# 按 GSM8K 测试口径保留正常 EOS；accuracy / perf 都使用 ignore_eos=False。
"$PYTHON" - "$CONFIG_PATH" "$MODEL_PATH" "$MODEL_NAME" "$HOST_IP" "$HOST_PORT" "$MAX_OUT_LEN" <<'PY'
import ast
from datetime import datetime
import os
import pathlib
import tempfile
import shutil
import sys

config_path, model_path, model_name, host_ip, host_port, output_len = sys.argv[1:]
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

updates = dict(path=model_path, model=model_name, host_ip=host_ip, host_port=int(host_port),
               max_out_len=int(output_len), batch_size=128, stream=False, url="")
for key, value in updates.items():
    set_field(model_node, key, value)
if os.environ.get("OPENAI_API_KEY"):
    set_field(model_node, "api_key", "__import__('os').environ.get('OPENAI_API_KEY', '')", expression=True)
generation = fields(model_node).get("generation_kwargs")
ignore_eos = False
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

echo "[WARN] AISBench max_out_len=$MAX_OUT_LEN，batch_size=128；AFD 请求应发到 Attention 端口 $HOST_PORT。"
echo '[WARN] 框架侧若设置独立输出上限，应大于本次输出长度，建议留余量。'
echo "[WARN] vLLM --max-model-len 是输入+输出总长度，必须容纳实际 prompt + $MAX_OUT_LEN tokens，并留有余量。"
if [[ "$MODE" == accuracy ]]; then
    echo '[WARN] 精度测试 ignore_eos=False；输出预算需覆盖推理/思考和最终答案。'
    echo '[WARN] 如果出现 finish_reason=length 或回答被截断，应先增大测试/服务端长度限制再重测，不能直接判为模型精度下降。'
else
    echo '[AISBench] 性能测试也使用 ignore_eos=False，输出可提前 EOS；固定输出长度测试请使用 synthetic 脚本。'
fi

COMMAND=(
    ais_bench
    --models vllm_api_general_chat
    --datasets gsm8k_gen_0_shot_cot_chat_prompt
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
