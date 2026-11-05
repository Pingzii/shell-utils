#!/usr/bin/env bash
set -euo pipefail

# 旧容器补丁：补齐/更新 create_container.sh 中的全部六个别名。
# glog、plog、plogls、plogerr、ais、ais_vllm_api；已有同名别名同步为当前定义。
# 用法：bash update_container_bashrc.sh，然后 source ~/.bashrc。
# 不创建容器、不安装软件、不配置代理，也不自动 source 已有 .bashrc。
# 可选：PYTHON、BASHRC_FILE、AISBENCH_PACKAGE_DIR。

if [[ $# -ne 0 ]]; then
    echo "用法：bash $0（执行后 source ~/.bashrc）" >&2
    exit 2
fi
PYTHON="${PYTHON:-python3}"
command -v "$PYTHON" >/dev/null 2>&1 || { echo "[ERROR] 未找到 $PYTHON" >&2; exit 1; }

"$PYTHON" - "${BASHRC_FILE:-$HOME/.bashrc}" <<'PY'
from datetime import datetime
from importlib.util import find_spec
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

bashrc = Path(sys.argv[1])
package_dir = Path(os.environ.get("AISBENCH_PACKAGE_DIR", "/usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench"))
if "AISBENCH_PACKAGE_DIR" not in os.environ:
    spec = find_spec("ais_bench")
    if spec is not None and spec.submodule_search_locations:
        package_dir = Path(next(iter(spec.submodule_search_locations))).resolve()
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
