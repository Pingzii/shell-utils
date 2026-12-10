#!/usr/bin/env bash
# 用途：将仓库内置 GSM8K 校验后部署到当前 AISBench 包，完全使用本地数据。
# 执行位置：已安装 AISBench 的测试环境，当前目录为仓库根目录。
# 前提：Python 3；保留 datasets/ 下的 zip、manifest 和 LICENSE；无需联网下载数据。
# 使用示例：
#   bash scripts/install_gsm8k.sh
#   bash scripts/install_gsm8k.sh --required
#   bash scripts/install_gsm8k.sh --required --package-dir /path/to/ais_bench
# --package-dir 必须是 ais_bench 包目录，不是其父目录；示例路径需替换。
# 默认按当前 Python 的 pip show 定位，未安装时提示暂缓；--required 将此情况视为失败。
# 可用 --data-dir 指定数据资源目录；输出 <包目录>/datasets/gsm8k/。
# 相同数据跳过，已有不同数据先备份；不安装 AISBench、不运行评测。
#
# 从 shell-utils 内置数据包部署 GSM8K；不联网、不安装 Python 包。
# bash install_gsm8k.sh [--required] [--package-dir /path/to/ais_bench]
# 默认按 pip show 定位，Editable project location/ais_bench 优先于 Location/ais_bench。
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PYTHON="${PYTHON:-python3}"
# 仓库布局：scripts/ 与 datasets/ 同级；容器共享目录仍兼容脚本与 datasets/ 平铺。
DATA_DIR="$SCRIPT_DIR/../datasets"
if [[ -f "$SCRIPT_DIR/datasets/gsm8k.manifest.json" ]]; then
    DATA_DIR="$SCRIPT_DIR/datasets"
fi
"$PYTHON" - "$DATA_DIR" "$@" <<'PY'
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile

DATA_NAMES = {"train.jsonl", "test.jsonl", "train_socratic.jsonl", "test_socratic.jsonl"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def locate_package():
    result = subprocess.run([sys.executable, "-m", "pip", "show", "ais_bench_benchmark"],
                            capture_output=True, text=True)
    if result.returncode:
        return None
    fields = {}
    for line in result.stdout.splitlines():
        key, separator, value = line.partition(":")
        if separator:
            fields[key.strip()] = value.strip()
    location = fields.get("Editable project location") or fields.get("Location")
    if not location:
        raise RuntimeError("pip show 未返回 Editable project location 或 Location")
    return Path(location) / "ais_bench"


def bundle_payloads(data_dir):
    manifest = json.loads((data_dir / "gsm8k.manifest.json").read_text(encoding="utf-8"))
    if manifest.get("schema") != 1 or {item["name"] for item in manifest["files"]} != DATA_NAMES:
        raise RuntimeError("不识别的 GSM8K 数据清单")
    archive = data_dir / "gsm8k.zip"
    if archive.stat().st_size != manifest["archive_bytes"] or digest(archive.read_bytes()) != manifest["archive_sha256"]:
        raise RuntimeError("仓库内 gsm8k.zip 的大小或 SHA256 不匹配，请重新同步数据包")
    payloads = {}
    with zipfile.ZipFile(archive) as bundle:
        for item in manifest["files"]:
            if item["entry"] != "gsm8k/" + item["name"] or not 0 < item["bytes"] < 8 * 1024 * 1024:
                raise RuntimeError("GSM8K 清单包含非法路径或大小")
            info = bundle.getinfo(item["entry"])
            if info.file_size != item["bytes"]:
                raise RuntimeError("GSM8K 压缩包文件大小不匹配：" + item["name"])
            with bundle.open(info) as source:
                content = source.read(item["bytes"] + 1)
            if len(content) != item["bytes"] or digest(content) != item["sha256"] or len(content.splitlines()) != item["rows"]:
                raise RuntimeError("GSM8K 文件校验失败：" + item["name"])
            payloads[item["name"]] = content
    license_data = (data_dir / "GSM8K.LICENSE").read_bytes()
    if digest(license_data) != manifest["license"]["sha256"]:
        raise RuntimeError("GSM8K 许可文件校验失败")
    payloads["LICENSE"] = license_data
    return payloads, manifest


def deploy(data_dir, package_dir):
    if not package_dir.is_dir():
        raise RuntimeError("AISBench 包目录不存在：" + str(package_dir))
    # 所有源文件校验完成后才允许改目标目录；不使用 extractall。
    payloads, manifest = bundle_payloads(data_dir)
    target = package_dir / "datasets/gsm8k"
    changed = {name: content for name, content in payloads.items()
               if not (target / name).is_file() or digest((target / name).read_bytes()) != digest(content)}
    if not changed:
        print("[GSM8K] 内置数据已就绪，跳过重复复制：" + str(target))
        return dict(target=str(target), copied=0, backup=None)
    target.mkdir(parents=True, exist_ok=True)
    existing = [name for name in changed if (target / name).exists()]
    if any(not (target / name).is_file() for name in existing):
        raise RuntimeError("目标数据路径被非文件占用，未覆盖")
    backup = None
    if existing:
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S") + "_" + uuid.uuid4().hex[:8]
        backup = target / ".shell-utils-backups" / stamp
        backup.mkdir(parents=True)
        for name in existing:
            shutil.copy2(target / name, backup / name)
        print("[GSM8K] 原有不同数据已备份：" + str(backup))
    applied = []
    with tempfile.TemporaryDirectory(prefix=".gsm8k-install-", dir=target.parent) as directory:
        staging = Path(directory)
        for name, content in changed.items():
            (staging / name).write_bytes(content)
        try:
            for name in changed:
                os.replace(staging / name, target / name)
                applied.append(name)
        except OSError:
            # 只回滚本次修改的固定文件，保留用户其他数据。
            for name in reversed(applied):
                if name in existing:
                    shutil.copy2(backup / name, staging / name)
                    os.replace(staging / name, target / name)
                else:
                    (target / name).unlink()
            raise
    print("[GSM8K] 已从 shell-utils 内置包部署：" + str(target))
    counts = {item["name"]: item["rows"] for item in manifest["files"]}
    print(f'[GSM8K] train={counts["train.jsonl"]}，test={counts["test.jsonl"]}；包含对应 Socratic 版本。')
    return dict(target=str(target), copied=len(changed), backup=str(backup) if backup else None)


def main(argv, default_data_dir):
    parser = argparse.ArgumentParser(description="Deploy bundled GSM8K into the active AISBench package")
    parser.add_argument("--package-dir", default=os.environ.get("AISBENCH_PACKAGE_DIR"))
    parser.add_argument("--data-dir", default=default_data_dir)
    parser.add_argument("--required", action="store_true")
    args = parser.parse_args(argv)
    try:
        package_dir = Path(args.package_dir) if args.package_dir else locate_package()
        if package_dir is None:
            if args.required:
                raise RuntimeError("当前 Python 环境未安装/无法查询 ais_bench_benchmark")
            print("[GSM8K] 当前 Python 未检测到 AISBench，暂缓部署；安装后运行 install_gsm8k.sh 或 aisbench_run.sh 自动补齐。")
            return 0
        deploy(Path(args.data_dir), package_dir)
        return 0
    except (OSError, RuntimeError, ValueError, KeyError, zipfile.BadZipFile) as exc:
        print("[ERROR] GSM8K 部署失败：" + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[2:], sys.argv[1]))
PY
