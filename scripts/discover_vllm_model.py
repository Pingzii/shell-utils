#!/usr/bin/env python3
# 用途：发现运行中的 vLLM API、真实模型名和本机可用权重路径，向 stdout 输出 JSON。
# 执行位置：能访问目标服务且可读取 tokenizer/权重目录的测试环境；从仓库根目录执行。
# 前提：Python 3 和 curl；本地进程补充发现使用 /proc，可用 ss 时进一步核实监听端口。
# 使用示例：
#   python3 scripts/discover_vllm_model.py
#   python3 scripts/discover_vllm_model.py --port 18000
#   python3 scripts/discover_vllm_model.py --host 192.0.2.10 --port 18000 --model-path /mnt/share/weight/DeepSeek-V4-Flash
#   python3 scripts/discover_vllm_model.py --port 18000 --model DeepSeek-V4-Flash > service_info.json
# 192.0.2.10 为示例地址，需替换为实际主机；鉴权通过 OPENAI_API_KEY 环境变量提供。
# 多服务/多模型时用 --port/--model 选择；远端服务的路径不可本地读取时须传 --model-path。
# JSON 字段包括 host、port、model_name、model_path、port_source、path_source。
# 成功退出0，失败退出2且错误写 stderr；不会安装软件或改服务配置。
#
"""Resolve a running vLLM service from /v1/models without guessing model names."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1", "0.0.0.0"}
COMMON_PORTS = (18000, 8000)


class DiscoveryError(Exception):
    pass


def safe_text(value, label):
    if not isinstance(value, str) or not value or any(char in value for char in "\r\n\0"):
        raise DiscoveryError(f"{label} 为空或包含非法字符")
    return value


def port_number(value):
    try:
        number = int(str(value), 10)
    except ValueError:
        raise DiscoveryError("端口必须是 1～65535 的整数")
    if not 1 <= number <= 65535:
        raise DiscoveryError("端口必须是 1～65535 的整数")
    return number


def option(argv, name):
    for index, value in enumerate(argv):
        if value == name and index + 1 < len(argv):
            return argv[index + 1]
        if value.startswith(name + "="):
            return value.split("=", 1)[1]
    return None


def parse_process(argv, pid, cwd=None, same_mount=True):
    start = None
    for index, value in enumerate(argv[:-1]):
        if Path(value).name in ("vllm", "vllm.exe") and argv[index + 1] == "serve":
            start = index + 2
            break
    legacy = any(value in ("vllm.entrypoints.openai.api_server",
                           "vllm.entrypoints.launchers.api_server.entry") for value in argv)
    # setproctitle 后原启动参数可能只剩 VLLM::APIServer 名称。
    titled_api = bool(argv) and argv[0].lower().startswith("vllm::apiserver")
    if start is None and not legacy and not titled_api:
        return None
    model = option(argv, "--model")
    if model is None and start is not None and start < len(argv) and not argv[start].startswith("-"):
        model = argv[start]
    explicit_port = option(argv, "--port")
    try:
        port = port_number(explicit_port) if explicit_port is not None else None
    except DiscoveryError:
        return None
    role = None
    try:
        extra = json.loads(option(argv, "--additional-config") or "{}")
        role = extra.get("afd", {}).get("role")
    except (ValueError, AttributeError):
        pass
    aliases = []
    for index, value in enumerate(argv):
        if value == "--served-model-name":
            for alias in argv[index + 1:]:
                if alias.startswith("-"):
                    break
                aliases.append(alias)
            break
        if value.startswith("--served-model-name="):
            aliases.append(value.split("=", 1)[1])
            break
    path = None
    if model and same_mount:
        value = Path(model)
        if value.is_absolute():
            path = str(value)
        elif cwd:
            path = str(Path(cwd) / value)
    return dict(pid=pid, port=port, model_path=path, aliases=aliases,
                role=role, same_mount=same_mount, host=option(argv, "--host"))


def collect_processes(proc_root=Path("/proc")):
    """Read only vLLM command lines in this network namespace; never read environ."""
    try:
        network = os.readlink(proc_root / "self/ns/net")
        mount = os.readlink(proc_root / "self/ns/mnt")
    except OSError:
        return []
    result = []
    for directory in proc_root.iterdir():
        if not directory.name.isdigit():
            continue
        try:
            if os.readlink(directory / "ns/net") != network:
                continue
            argv = [part.decode("utf-8", errors="replace")
                    for part in (directory / "cmdline").read_bytes().split(b"\0") if part]
            same_mount = os.readlink(directory / "ns/mnt") == mount
            cwd = os.readlink(directory / "cwd") if same_mount else None
            record = parse_process(argv, int(directory.name), cwd, same_mount)
            if record:
                result.append(record)
        except (OSError, ValueError):
            continue
    return result


def collect_listening_ports(host, records):
    """Read current-namespace TCP listeners owned by recognized vLLM API processes."""
    api_records = {record["pid"]: record for record in records if record.get("role") != "ffn"}
    executable = shutil.which("ss")
    if not api_records or not executable:
        return set()
    try:
        result = subprocess.run([executable, "-ltnpH"], capture_output=True, text=True,
                                encoding="utf-8", errors="replace", timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return set()
    if result.returncode:
        return set()
    allowed = {"*", "0.0.0.0", "::", host}
    if host == "localhost":
        allowed.update(("127.0.0.1", "::1"))
    ports = set()
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) < 4 or ":" not in fields[3]:
            continue
        address, value = fields[3].rsplit(":", 1)
        if address.strip("[]") not in allowed:
            continue
        try:
            number = port_number(value)
        except DiscoveryError:
            continue
        owners = {int(pid) for pid in re.findall(r"pid=(\d+)", line)}
        for pid in owners & api_records.keys():
            declared = api_records[pid]["port"]
            if declared is None or declared == number:
                ports.add(number)
                break
    return ports


def listener_owners(port, host):
    executable = shutil.which("ss")
    if not executable:
        return set()
    try:
        result = subprocess.run([executable, "-ltnpH", f"sport = :{port}"],
                                capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return set()
    owners = set()
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) < 4:
            continue
        address = fields[3].rsplit(":", 1)[0].strip("[]")
        allowed = {"*", "0.0.0.0", "::", host}
        if host == "localhost":
            allowed.update(("127.0.0.1", "::1"))
        if address not in allowed:
            continue
        owners.update(int(value) for value in re.findall(r"pid=(\d+)", line))
    # A CLI launcher can be the parent of an API-server worker that owns the socket.
    for pid in list(owners):
        visited = set()
        for _ in range(32):
            if pid in visited or pid < 2:
                break
            visited.add(pid)
            owners.add(pid)
            try:
                text = Path(f"/proc/{pid}/status").read_text()
                pid = int(re.search(r"^PPid:\s*(\d+)", text, re.M).group(1))
            except (OSError, ValueError, AttributeError):
                break
    return owners


def fetch_models(host, port, timeout=5):
    executable = shutil.which("curl")
    if not executable:
        raise DiscoveryError("未找到 curl")
    address = f"[{host}]" if ":" in host else host
    endpoint = f"http://{address}:{port}/v1/models"
    environment = dict(os.environ)
    environment.pop("LD_LIBRARY_PATH", None)
    environment.pop("LD_PRELOAD", None)
    command = [executable, "--silent", "--show-error", "--noproxy", host,
               "--connect-timeout", "2", "--max-time", str(timeout),
               "--max-filesize", "1048576", "--write-out", "\n%{http_code}", endpoint]
    token = os.environ.get("OPENAI_API_KEY", "")
    curl_config = None
    if token:
        if any(char in token for char in "\r\n\0"):
            raise DiscoveryError("OPENAI_API_KEY 包含非法字符")
        # Read authentication from stdin rather than exposing the key in process arguments.
        escaped = token.replace("\\", "\\\\").replace('"', '\\"')
        curl_config = 'header = "Authorization: Bearer ' + escaped + '"\n'
        command[1:1] = ["--config", "-"]
    try:
        result = subprocess.run(command, input=curl_config, capture_output=True, text=True, encoding="utf-8", errors="replace",
                                env=environment, timeout=timeout + 2)
    except (OSError, subprocess.TimeoutExpired):
        raise DiscoveryError(f"{host}:{port} 请求失败或超时")
    if result.returncode:
        raise DiscoveryError(f"{host}:{port} 无法访问 /v1/models")
    body, separator, status = result.stdout.rpartition("\n")
    if not separator or not status.startswith("2"):
        hint = "；请设置 OPENAI_API_KEY" if status in ("401", "403") else ""
        raise DiscoveryError(f"{host}:{port} /v1/models HTTP {status or 'unknown'}{hint}")
    try:
        payload = json.loads(body)
        cards = payload["data"]
        if not isinstance(cards, list) or not cards:
            raise ValueError()
        seen = set()
        for card in cards:
            name = safe_text(card.get("id"), "服务模型名")
            if name in seen:
                raise ValueError()
            seen.add(name)
    except (ValueError, KeyError, TypeError, AttributeError, DiscoveryError):
        raise DiscoveryError(f"{host}:{port} 未返回有效的 OpenAI 模型列表")
    return cards


def process_path(records, port, model_name, owners):
    candidates = {}
    for record in records:
        path = record.get("model_path")
        if (record["port"] not in (None, port) or record["pid"] not in owners
                or record.get("role") == "ffn" or not path):
            continue
        if record["aliases"] and model_name not in record["aliases"]:
            continue
        candidate = Path(path)
        if candidate.is_absolute() and candidate.is_dir():
            candidates.setdefault(str(candidate.resolve()), []).append(record["pid"])
    if len(candidates) == 1:
        path, pids = next(iter(candidates.items()))
        return path, "监听进程启动参数（PID " + ",".join(map(str, sorted(pids))) + "）"
    if len(candidates) > 1:
        raise DiscoveryError("对应监听进程存在多个权重目录，请用 --model-path 明确指定")
    return None, None


def resolve(host="127.0.0.1", port=None, model_name=None, model_path=None):
    host = safe_text(host.strip().strip("[]"), "服务主机")
    if any(char.isspace() for char in host) or "/" in host or "@" in host:
        raise DiscoveryError("--host 只填写主机名或 IP，不包含协议或路径")
    if host == "0.0.0.0":
        host = "127.0.0.1"
    local = host in LOCAL_HOSTS
    records = collect_processes() if local else []
    if local:
        allowed_hosts = {None, "0.0.0.0", "::", host}
        if host == "localhost":
            allowed_hosts.update(("127.0.0.1", "::1"))
        records = [record for record in records if record.get("host") in allowed_hosts]
    socket_ports = collect_listening_ports(host, records) if local and port is None else set()
    declared_ports = {record["port"] for record in records
                      if record.get("role") != "ffn" and record["port"] is not None}
    if port is not None:
        ports = [port_number(port)]
    else:
        ports = sorted(set(COMMON_PORTS) | declared_ports | socket_ports)
        excluded = {record["port"] for record in records if record.get("role") == "ffn" and record["port"] is not None}
        ports = [number for number in ports if number not in excluded]
        if len(ports) > 16:
            raise DiscoveryError("检测到过多本地服务端口，请用 --port 明确指定")
    services, errors = [], []
    for number in ports:
        try:
            cards = fetch_models(host, number)
            if model_name and not any(card["id"] == model_name for card in cards):
                errors.append(f"{host}:{number} 没有模型 {model_name}")
                continue
            services.append((number, cards))
        except DiscoveryError as exc:
            errors.append(str(exc))
    if not services:
        raise DiscoveryError("没有找到可用模型服务。请检查 Attention 端口，或用 --host / --port 指定。\n"
                             + "\n".join(errors))
    if len(services) > 1:
        details = "; ".join(f"{host}:{number} -> " + ", ".join(card["id"] for card in cards)
                            for number, cards in services)
        raise DiscoveryError("发现多个服务，请用 --port 选择：" + details)
    number, cards = services[0]
    if any(record["port"] == number and record.get("role") == "ffn" for record in records):
        raise DiscoveryError(f"{number} 是 AFD FFN 端口；GSM8K 应连接 Attention API 端口")
    if model_name:
        card = next(card for card in cards if card["id"] == model_name)
    elif len(cards) == 1:
        card = cards[0]
    else:
        raise DiscoveryError("服务返回多个模型，请用 --model 选择：" + ", ".join(card["id"] for card in cards))
    name = safe_text(card["id"], "服务模型名")
    path, source = None, None
    if model_path:
        path = Path(safe_text(model_path, "模型路径")).expanduser().resolve()
        if not path.is_dir():
            raise DiscoveryError("--model-path 不是本机可用目录：" + str(path))
        path, source = str(path), "显式参数"
    else:
        for key in ("root", "id"):
            value = card.get(key)
            if isinstance(value, str) and value and not any(char in value for char in "\r\n\0"):
                candidate = Path(value)
                if candidate.is_absolute() and candidate.is_dir():
                    path, source = str(candidate.resolve()), "GET /v1/models: " + key
                    break
        if path is None and local:
            path, source = process_path(records, number, name, listener_owners(number, host))
        if path is None:
            raise DiscoveryError("服务已找到模型名，但没有返回本机可用的权重目录；"
                                 "远端路径可能未挂载，请用 --model-path 指定本机 tokenizer/权重目录")
    port_source = ("显式参数" if port is not None else "vLLM 实际监听端口" if number in socket_ports
                   else "vLLM 启动参数" if number in declared_ports else "常见端口 HTTP 验证")
    return dict(host=host, port=number, port_source=port_source, model_name=name, model_path=path,
                model_source="GET /v1/models: id", path_source=source,
                max_model_len=card.get("max_model_len"))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port")
    parser.add_argument("--model")
    parser.add_argument("--model-path")
    args = parser.parse_args(argv)
    try:
        print(json.dumps(resolve(args.host, args.port, args.model, args.model_path), ensure_ascii=False))
        return 0
    except (DiscoveryError, OSError) as exc:
        print("[ERROR] " + str(exc), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
