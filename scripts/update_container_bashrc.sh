#!/usr/bin/env bash
# 用途：为已有容器补齐/更新 glog、plog、plogls、plogerr、ais、ais_vllm_api 六个别名。
# 执行位置：已有 AISBench 的容器内，当前目录为完整仓库根目录。
# 前提：Python 3、Bash、已安装 ais_bench_benchmark 和内置 datasets/ 资源。
# 使用示例：
#   bash scripts/update_container_bashrc.sh
#   source ~/.bashrc
# 先写到单独文件检查，再按需要加载：
#   BASHRC_FILE=/tmp/afd-aliases.bashrc bash scripts/update_container_bashrc.sh
#   source /tmp/afd-aliases.bashrc
# 会先部署内置 GSM8K，再备份/修改目标 .bashrc；不自动 source，不创建容器。
# 可用 PYTHON 选择解释器；不接收位置参数，也不支持 --help。
#
set -euo pipefail

# 旧容器补丁：补齐/更新 create_container.sh 中的全部六个别名。
# glog、plog、plogls、plogerr、ais、ais_vllm_api；已有同名别名同步为当前定义。
# 用法：bash update_container_bashrc.sh，然后 source ~/.bashrc。
# 不创建容器、不安装软件、不配置代理，也不自动 source 已有 .bashrc。
# 可选：PYTHON、BASHRC_FILE、AISBENCH_PACKAGE_DIR。
# 默认按 pip show 定位：Editable project location/ais_bench 优先于 Location/ais_bench。

if [[ $# -ne 0 ]]; then
    echo "用法：bash $0（执行后 source ~/.bashrc）" >&2
    exit 2
fi
PYTHON="${PYTHON:-python3}"
command -v "$PYTHON" >/dev/null 2>&1 || { echo "[ERROR] 未找到 $PYTHON" >&2; exit 1; }
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# 旧容器更新别名时，一并部署仓库内置的 GSM8K。
bash "$SCRIPT_DIR/install_gsm8k.sh" --required

"$PYTHON" - "${BASHRC_FILE:-$HOME/.bashrc}" <<'PY'
from datetime import datetime
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

bashrc = Path(sys.argv[1])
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
    package_dir = Path(os.environ["AISBENCH_PACKAGE_DIR"]) if os.environ.get("AISBENCH_PACKAGE_DIR") else aisbench_package_dir()
except RuntimeError as exc:
    raise SystemExit(f"[ERROR] {exc}；也可显式设置 AISBENCH_PACKAGE_DIR")
config_dir = package_dir / "benchmark/configs/models/vllm_api"
original = bashrc.read_text(encoding="utf-8") if bashrc.exists() else ""
content = original
missing = []
definitions = []
aliases = {
    "glog": "git log --oneline -5",
    "plog": "cd ~/ascend/log/debug/plog",
    "plogls": "ls -lht ~/ascend/log/debug/plog | head -30",
    "plogerr": r'grep -iE "ERROR|kernel|kernel_name|operator|\bOOM\b|hccl"',
    "ais": "cd -- " + shlex.quote(str(package_dir)),
    "ais_vllm_api": "cd -- " + shlex.quote(str(config_dir)),
}
for name, command in aliases.items():
    definition = f"alias {name}=" + shlex.quote(command)
    definitions.append(definition)
    pattern = re.compile(r"^([ \t]*)alias[ \t]+" + re.escape(name) + r"=.*$", re.MULTILINE)
    if pattern.search(content):
        content = pattern.sub(lambda match: match.group(1) + definition, content)
    else:
        missing.append(definition)
if missing:
    if content and not content.endswith("\n"):
        content += "\n"
    content += "\n# Container aliases (from create_container.sh)\n" + "\n".join(missing) + "\n"

if content != original:
    # 只检查语法，不执行原文件中的代理、cd 等命令。
    check = subprocess.run(["bash", "-n"], input=content.encode("utf-8"), capture_output=True)
    if check.returncode:
        raise SystemExit("[ERROR] .bashrc 语法检查失败，未修改：\n" + check.stderr.decode("utf-8", errors="replace"))
    bashrc.parent.mkdir(parents=True, exist_ok=True)
    if bashrc.exists():
        backup = bashrc.with_name(bashrc.name + ".bak.container-aliases." + datetime.now().strftime("%Y%m%d_%H%M%S_%f"))
        shutil.copy2(bashrc, backup)
        print("[INFO] 原配置备份：", backup)
    bashrc.write_text(content, encoding="utf-8", newline="\n")
    print("[OK] 已更新：", bashrc)
else:
    print("[OK] 别名已是最新，无需重复写入：", bashrc)

print("[INFO] create_container.sh 的全部六个别名（直接输入名称使用）：")
for definition in definitions:
    print("  " + definition)
for directory in (package_dir, config_dir):
    if not directory.is_dir():
        print("[WARN] 目录尚不存在，安装 AISBench 后再使用，或设置 AISBENCH_PACKAGE_DIR：", directory)
print("[INFO] 当前终端执行：source " + shlex.quote(str(bashrc)))
print("[INFO] 已补齐/更新全部六个别名；其余代理、环境变量和工作目录配置保留。")
PY
