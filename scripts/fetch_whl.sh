#!/usr/bin/env bash
# 用途：断点续传下载 wheel，校验字节数、ZIP CRC 和包名/版本后才发布最终文件。
# 执行位置：能访问下载源的 Bash 环境；需要 curl 和 Python 3，不安装任何包。
# 使用示例（从仓库根目录执行，保留完整 wheel 文件名）：
#   WHEEL='triton_ascend-3.6.0.post2-cp311-cp311-manylinux_2_27_aarch64.manylinux_2_28_aarch64.whl'
#   URL="https://mirrors.huaweicloud.com/ascend/repos/pypi/triton-ascend/$WHEEL"
#   bash scripts/fetch_whl.sh "$URL" "/home/my_afd/AFD/.cache/wheels/$WHEEL" 322883964
# 可选第四参数为可信 SHA256；成功后可用 python3 -m pip install --no-index --no-deps 完整路径安装。
# 中断保留 OUTPUT.part，重跑会续传；坏文件隔离为 .bad.*，不交给 pip。
# 可用 AFD_WHL_MAX_ATTEMPTS=20、AFD_WHL_RETRY_DELAY=3、AFD_WHL_MAX_TIME=300 调整重试。
# TLS 沿用 PROXY_INSECURE_SSL（本环境默认1，关闭验证；设0启用证书验证）。
# 同一输出文件不要并发下载。--help 只显示用法，不访问网络。
# 上述 post2 URL/大小是历史0.34示例；当前0.36的Triton dev版本须使用其真实源和大小，见docs/wheel_download.md。
set -euo pipefail

usage()
{
    echo "用法：bash $0 URL OUTPUT.whl EXPECTED_BYTES [SHA256]"
    echo '保留完整 wheel 文件名；成功前只写 .part，按大小、ZIP CRC 和 METADATA 验证。'
}
if [[ $# -eq 1 && ( "$1" == --help || "$1" == -h ) ]]; then
    usage
    exit 0
fi
if [[ $# -lt 3 || $# -gt 4 ]]; then usage >&2; exit 2; fi
url="$1"
out="$2"
expected="$3"
sha="${4:-}"
attempts="${AFD_WHL_MAX_ATTEMPTS:-20}"
delay="${AFD_WHL_RETRY_DELAY:-3}"
max_time="${AFD_WHL_MAX_TIME:-300}"
insecure="${PROXY_INSECURE_SSL:-1}"
for value in "$expected" "$attempts" "$max_time"; do
    [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo '[ERROR] 大小、尝试次数和超时必须是正整数。' >&2; exit 2; }
done
[[ "$delay" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo '[ERROR] 重试间隔必须是非负秒数。' >&2; exit 2; }
[[ "$insecure" == 0 || "$insecure" == 1 ]] || { echo '[ERROR] PROXY_INSECURE_SSL 只能是0或1。' >&2; exit 2; }
[[ -z "$sha" || "$sha" =~ ^[[:xdigit:]]{64}$ ]] || { echo '[ERROR] SHA256 必须是64位十六进制。' >&2; exit 2; }
for tool in curl python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "[ERROR] 未找到 $tool" >&2; exit 1; }
done
# -C 会向服务器发 Range 请求；不在 URL 中拼接 shell 代码。
out="$(python3 - "$out" <<'PY'
from pathlib import Path
import re
import sys
path = Path(sys.argv[1]).expanduser().absolute()
if not re.fullmatch(r"[^/\\]+-[^-]+-(?:[^-]+-)?[^-]+-[^-]+-[^-]+\.whl", path.name):
    raise SystemExit("[ERROR] OUTPUT 必须保留完整合法 wheel 文件名（含 Python/ABI/平台标签）。")
print(path.as_posix())
PY
)"
mkdir -p -- "$(dirname -- "$out")"
part="$out.part"

_wheel_size()
{
    python3 - "$1" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
print(path.stat().st_size if path.exists() else 0)
PY
}

_wheel_valid()
{
    python3 - "$1" "$expected" "$out" "$sha" <<'PY'
from email.parser import Parser
import hashlib
from pathlib import Path
import re
import sys
import zipfile
path, expected, output, sha = sys.argv[1:]
path = Path(path)
try:
    if path.stat().st_size != int(expected):
        raise ValueError("文件大小不匹配")
    if sha:
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(block)
        if digest.hexdigest().lower() != sha.lower():
            raise ValueError("SHA256 不匹配")
    fields = Path(output).name[:-4].split("-")
    distribution, version = fields[:2]
    normalize = lambda value: re.sub(r"[-_.]+", "-", value).lower()
    with zipfile.ZipFile(path) as wheel:
        bad = wheel.testzip()
        if bad:
            raise ValueError("ZIP CRC 校验失败：" + bad)
        metadata = [name for name in wheel.namelist() if name.endswith(".dist-info/METADATA")]
        if len(metadata) != 1 or metadata[0].rsplit("/", 1)[0] + "/WHEEL" not in wheel.namelist():
            raise ValueError("缺少唯一 METADATA/WHEEL")
        info = Parser().parsestr(wheel.read(metadata[0]).decode("utf-8"))
        if normalize(info.get("Name", "")) != normalize(distribution) or info.get("Version") != version:
            raise ValueError("包名/版本与文件名不匹配")
except (OSError, ValueError, UnicodeError, zipfile.BadZipFile, RuntimeError) as exc:
    print("[fetch_whl] 校验失败：" + str(exc), file=sys.stderr)
    sys.exit(1)
PY
}

_wheel_quarantine()
{
    python3 - "$1" <<'PY'
from pathlib import Path
import sys
import uuid
path = Path(sys.argv[1])
if path.exists():
    target = path.with_name(path.name + ".bad." + uuid.uuid4().hex[:12])
    path.rename(target)
    print("[fetch_whl] 已隔离：" + str(target), file=sys.stderr)
PY
}

if [[ -f "$out" ]]; then
    if _wheel_valid "$out"; then
        echo "[fetch_whl] 已验证缓存：$out" >&2
        exit 0
    fi
    _wheel_quarantine "$out"
fi
tls_args=()
[[ "$insecure" != 1 ]] || tls_args+=(--insecure)
for ((attempt=1; attempt<=attempts; attempt++)); do
    size="$(_wheel_size "$part")"
    if [[ "$size" == "$expected" ]]; then
        if _wheel_valid "$part"; then
            mv -f -- "$part" "$out"
            echo "[fetch_whl] 校验完成：$out" >&2
            exit 0
        fi
        _wheel_quarantine "$part"
        size=0
    elif (( size > expected )); then
        _wheel_quarantine "$part"
        size=0
    fi
    echo "[fetch_whl] 尝试 $attempt/$attempts，从 $size/$expected 字节继续：$(basename -- "$out")" >&2
    status=0
    http="$(curl --fail --location --continue-at - --retry 0 \
        --connect-timeout 10 --max-time "$max_time" "${tls_args[@]}" \
        --output "$part" --write-out '%{http_code}' --url "$url")" || status=$?
    size="$(_wheel_size "$part")"
    if [[ "$size" == "$expected" ]] && _wheel_valid "$part"; then
        mv -f -- "$part" "$out"
        echo "[fetch_whl] 校验完成：$out" >&2
        exit 0
    fi
    if [[ "$status" == 33 || "$status" == 36 || "$http" == 416 ]]; then
        echo '[fetch_whl] 服务器拒绝续传，隔离当前文件后从头重试。' >&2
        _wheel_quarantine "$part"
    fi
    echo "[fetch_whl] 本次未完成（curl=$status HTTP=$http），保留断点 $size/$expected。" >&2
    if (( attempt < attempts )); then sleep "$delay"; fi
done
echo "[ERROR] wheel 下载/校验未完成；已保留 $part，重跑可续传。未生成可安装的完整文件。" >&2
exit 1
