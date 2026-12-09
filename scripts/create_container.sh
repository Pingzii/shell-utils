#!/usr/bin/env bash
#
# =============================================================================
# create_container.sh
#
# 用法：
#
#   bash create_container.sh <IMAGE> <CONTAINER_NAME> host
#   bash create_container.sh <IMAGE> <CONTAINER_NAME> port <HOST_PORT:CONTAINER_PORT> [...]
#
# 运行时输入 /home 下的目录名，回车默认 s00988495。
# 也可设置 AFD_HOME_NAME=s00988495_xxxx 跳过提问；该选择会传入容器，
# 并写入 /root/.bashrc，供后续 AFD 构建沿用。
#
# 示例：
#
#   # 使用 host 网络
#   bash create_container.sh \
#       vllm-ascend:dev-26.1.0.day20260817-A5-py311-openEuler24.03-lts-aarch64 \
#       my-vllm \
#       host
#
#   # 使用 bridge 网络，并映射 SSH 与 vLLM 端口
#   bash create_container.sh \
#       vllm-ascend:dev-26.1.0.day20260817-A5-py311-openEuler24.03-lts-aarch64 \
#       my-vllm \
#       port \
#       2222:22 \
#       18000:18000
#
#
# Host 侧：
#   1. 创建 /home/<目录名>
#   2. 创建 /home/<目录名>/proxy.sh
#   3. source proxy.sh
#   4. 创建 / 启动 Docker 容器
#   5. 调用本脚本的 container 模式
#
# Container 侧：
#   1. source /home/<目录名>/proxy.sh
#   2. 配置 pip 阿里云源
#   3. 配置 git proxy
#   4. 关闭 git SSL verify
#   5. 配置 /root/.bashrc
#   6. 设置 alias:
#        glog='git log --oneline -5'
#        plog='cd ~/ascend/log/debug/plog'
#        plogls='ls -lht ~/ascend/log/debug/plog | head -30'
#        plogerr='grep -iE "ERROR|kernel|kernel_name|operator|\bOOM\b|hccl"'
#        ais：跳到 pip show 查出的 ais_bench 包目录（优先 editable 源码）
#        ais_vllm_api：跳到包内 benchmark/configs/models/vllm_api
#   7. 自动 cd /home/<目录名>
#   8. 进入交互式 bash
#
# 本脚本不负责：
#   - clone vLLM
#   - clone vLLM-Ascend
#   - clone afd-plugin
#   - 编译上述仓库
#
# =============================================================================

set -euo pipefail

# 启动时先展示目录选择方式。
printf '%s\n' \
    '[目录选择] /home 下的工作目录名可以自定义：' \
    '  直接回车：使用默认目录名 s00988495。' \
    '  输入名称：例如 s00988495_xxxx，使用 /home/s00988495_xxxx。' \
    '  预设名称：AFD_HOME_NAME=s00988495_xxxx bash create_container.sh ...'
if [[ -n "${AFD_HOME_NAME:-}" ]]; then
    printf '  当前已预设目录名：%s，将沿用该选择。\n' "$AFD_HOME_NAME"
fi



# =============================================================================
# 全局配置
# =============================================================================

RESOLVE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
AFD_ALLOW_NO_PROXY="${AFD_ALLOW_NO_PROXY:-0}"
[[ "$AFD_ALLOW_NO_PROXY" == 0 || "$AFD_ALLOW_NO_PROXY" == 1 ]] || {
    echo '[ERROR] AFD_ALLOW_NO_PROXY 只能是0或1。' >&2
    exit 2
}

_clear_proxy_state()
{
    ip_addr=''
    unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY PIP_PROXY
    unset AFD_PROXY_ENDPOINT AFD_PROXY_PORT
}

_load_proxy_file()
{
    if [[ "$AFD_ALLOW_NO_PROXY" == 1 ]]; then
        _clear_proxy_state
        echo '[INFO] 离线初始化：跳过代理解析、探测和配置。'
        return 0
    fi
    if ! source "$PROXY_FILE"; then
        _clear_proxy_state
        echo '[ERROR] 代理不可用；请检查 IPOP，或设置 AFD_ALLOW_NO_PROXY=1 进行离线初始化。' >&2
        return 1
    fi
}

configure_user_home()
{
    if [[ -z "${AFD_HOME_NAME:-}" ]]; then
        IFS= read -r -p "请输入 /home 下的目录名 [s00988495]: " AFD_HOME_NAME || true
        AFD_HOME_NAME="${AFD_HOME_NAME:-s00988495}"
    fi

    if [[ ! "$AFD_HOME_NAME" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
        echo "[ERROR] 目录名必须以字母、数字或下划线开头，且只能包含字母、数字、下划线、点和连字符。" >&2
        exit 2
    fi

    export AFD_HOME_NAME
    USER_HOME="/home/${AFD_HOME_NAME}"
    PROXY_FILE="${USER_HOME}/proxy.sh"
    SCRIPT_PATH="${USER_HOME}/create-container.sh"
}


# =============================================================================
# Container 模式
# =============================================================================

if [[ "${1:-}" == "--inside-container" ]]; then

    configure_user_home

    echo
    echo "==================================================================="
    echo "[INFO] Running container-side initialization"
    echo "==================================================================="
    echo


    # =========================================================================
    # 1. 创建工作目录
    # =========================================================================

    mkdir -p "$USER_HOME"


    # =========================================================================
    # 2. 检查 proxy.sh
    # =========================================================================

    if [[ ! -f "$PROXY_FILE" ]]; then
        echo "[ERROR] Proxy file not found:"
        echo "        $PROXY_FILE"
        exit 1
    fi


    # =========================================================================
    # 3. 加载 proxy
    # =========================================================================

    echo "[INFO] Loading proxy..."

    # shellcheck disable=SC1090
    _load_proxy_file

    echo "[INFO] ip_addr=$ip_addr"


    # =========================================================================
    # 4. 配置 pip 代理
    # =========================================================================

    echo
    echo "[INFO] Configuring pip mirror..."

    pip3 config set \
        global.index-url \
        "http://mirrors.aliyun.com/pypi/simple/"

    pip3 config set \
        global.trusted-host \
        "mirrors.aliyun.com"


    # =========================================================================
    # 5. 配置 git 代理
    # =========================================================================

    echo
    echo "[INFO] Configuring git proxy..."

    if [[ "$AFD_ALLOW_NO_PROXY" == 1 ]]; then
        git config --global --unset-all http.proxy || true
        git config --global --unset-all https.proxy || true
    else
        git config --global --replace-all http.proxy "$http_proxy"
        git config --global --replace-all https.proxy "$https_proxy"
    fi

    git config --global --replace-all \
        http.sslVerify \
        false

    export GIT_SSL_NO_VERIFY=1


    # =========================================================================
    # 6. 配置 /root/.bashrc
    # =========================================================================

    BASHRC="/root/.bashrc"

    START_MARKER="# >>> afd-container-env >>>"
    END_MARKER="# <<< afd-container-env <<<"


    # -------------------------------------------------------------------------
    # 删除旧配置块，防止重复追加
    # -------------------------------------------------------------------------

    if grep -Fq "$START_MARKER" "$BASHRC" 2>/dev/null ||
       grep -Fq '# >>> s00988495-env >>>' "$BASHRC" 2>/dev/null; then

        echo
        echo "[INFO] Removing old shell configuration..."

        sed -i \
            -e '/^# >>> afd-container-env >>>$/,/^# <<< afd-container-env <<<$/{d;}' \
            -e '/^# >>> s00988495-env >>>$/,/^# <<< s00988495-env <<<$/{d;}' \
            "$BASHRC"

    fi


    # -------------------------------------------------------------------------
    # 写入新的 shell 配置
    # -------------------------------------------------------------------------

    # 已安装 AISBench 时，自动部署仓库内置的 GSM8K；未安装则暂缓。
    SCRIPT_RESOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    bash "$SCRIPT_RESOURCE_DIR/install_gsm8k.sh"

    # 从当前 Python 的 pip show 获取安装路径：editable 源码优先于 Location。
    # 包尚未安装时跳过 AISBench 别名；安装后运行 update_container_bashrc.sh
    # 或 aisbench_gsm8k.sh 即可补齐，不写入猜测路径。
    AISBENCH_ALIASES=""
    if AISBENCH_ALIASES="$("${PYTHON:-python3}" - <<'PY'
from pathlib import Path
import shlex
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
    package_dir = aisbench_package_dir()
except RuntimeError as exc:
    print(f"[WARN] {exc}；暂不生成 ais / ais_vllm_api 别名", file=sys.stderr)
else:
    for name, directory in (
        ("ais", package_dir),
        ("ais_vllm_api", package_dir / "benchmark/configs/models/vllm_api"),
    ):
        print(f"alias {name}=" + shlex.quote("cd -- " + shlex.quote(str(directory))))
PY
)"; then
        :
    else
        AISBENCH_ALIASES=""
        echo "[WARN] 无法查询 AISBench 安装位置，暂不生成 ais / ais_vllm_api 别名。" >&2
    fi

    echo "[INFO] Writing /root/.bashrc configuration..."

    cat >> "$BASHRC" <<EOF

# >>> afd-container-env >>>

export AFD_HOME_NAME="$AFD_HOME_NAME"

# ============================================================================
# Proxy
# ============================================================================

if [[ "\${AFD_ALLOW_NO_PROXY:-0}" != 1 && -f "$PROXY_FILE" ]]; then
    source "$PROXY_FILE"
fi

export GIT_SSL_NO_VERIFY=1


# ============================================================================
# Git aliases
# ============================================================================

alias glog='git log --oneline -5'

# ============================================================================
# Ascend plog（算子 / HCCL 底层报错日志）
#   日志目录: ~/ascend/log/debug/plog
# ============================================================================

alias plog='cd ~/ascend/log/debug/plog'
alias plogls='ls -lht ~/ascend/log/debug/plog | head -30'
alias plogerr='grep -iE "ERROR|kernel|kernel_name|operator|\bOOM\b|hccl"'

# AISBench 路径别名：直接输入 ais / ais_vllm_api，不是 cd ais。
# 优先 Editable project location/ais_bench，否则 Location/ais_bench。
$AISBENCH_ALIASES


# ============================================================================
# Default working directory
# ============================================================================

if [[ -d "$USER_HOME" ]]; then
    cd "$USER_HOME"
fi


# <<< afd-container-env <<<

EOF


    # =========================================================================
    # 7. 当前 shell 立即生效
    # =========================================================================

    alias glog='git log --oneline -5'

    # Ascend plog（算子 / HCCL 底层报错日志）: ~/ascend/log/debug/plog
    alias plog='cd ~/ascend/log/debug/plog'
    alias plogls='ls -lht ~/ascend/log/debug/plog | head -30'
    alias plogerr='grep -iE "ERROR|kernel|kernel_name|operator|\bOOM\b|hccl"'

    eval "$AISBENCH_ALIASES"

    export GIT_SSL_NO_VERIFY=1

    cd "$USER_HOME"


    # =========================================================================
    # 8. 打印当前环境
    # =========================================================================

    echo
    echo "==================================================================="
    echo "[INFO] Container environment initialized"
    echo "==================================================================="
    echo

    echo "Workdir:"
    echo "  $USER_HOME"

    echo
    echo "Proxy IP:"
    echo "  ip_addr=$ip_addr"

    echo
    echo "pip index:"
    pip3 config get global.index-url || true

    echo
    echo "pip trusted-host:"
    pip3 config get global.trusted-host || true

    echo
    echo "git http.proxy:"
    git config --global --get http.proxy | sed -E 's#(https?://)[^/@]*@#\1<credentials>@#' || true

    echo
    echo "git https.proxy:"
    git config --global --get https.proxy | sed -E 's#(https?://)[^/@]*@#\1<credentials>@#' || true

    echo
    echo "git http.sslVerify:"
    git config --global --get http.sslVerify || true

    echo
    echo "GIT_SSL_NO_VERIFY:"
    echo "  $GIT_SSL_NO_VERIFY"

    echo
    echo "Git alias:"
    echo "  glog='git log --oneline -5'"

    echo
    echo "Ascend plog aliases（算子 / HCCL 底层报错日志）:"
    echo "  日志目录: ~/ascend/log/debug/plog"
    echo "  plog='cd ~/ascend/log/debug/plog'"
    echo "  plogls='ls -lht ~/ascend/log/debug/plog | head -30'"
    echo "  plogerr='grep -iE \"ERROR|kernel|kernel_name|operator|\bOOM\b|hccl\"'"

    echo
    echo "AISBench aliases（已写入 $BASHRC，直接输入名称即可跳转）:"
    if [[ -n "$AISBENCH_ALIASES" ]]; then
        alias ais ais_vllm_api
    else
        echo "  AISBench 尚未就绪，安装后运行 update_container_bashrc.sh 或 aisbench_gsm8k.sh 补齐。"
    fi

    echo
    echo "Current directory:"
    pwd

    echo
    echo "==================================================================="
    echo


    # =========================================================================
    # 9. 进入交互式 bash
    # =========================================================================

    exec bash -i

fi


# =============================================================================
#
# Host 模式
#
# =============================================================================


# =============================================================================
# 1. 参数检查与网络配置
# =============================================================================

usage() {
    echo
    echo "Usage:"
    echo
    echo "  Host network:"
    echo "    bash $0 <IMAGE> <CONTAINER_NAME> host"
    echo
    echo "  Port mapping with bridge network:"
    echo "    bash $0 <IMAGE> <CONTAINER_NAME> port <HOST_PORT:CONTAINER_PORT> [...]"
    echo
    echo "Examples:"
    echo
    echo "  bash $0 my-image:latest my-vllm host"
    echo "  bash $0 my-image:latest my-vllm port 2222:22"
    echo "  bash $0 my-image:latest my-vllm port 2222:22 18000:18000"
    echo
    echo "目录名：运行时输入，回车默认 s00988495；也可用 AFD_HOME_NAME 预设。"
    echo "  AFD_HOME_NAME=s00988495_xxxx bash $0 my-image:latest my-vllm host"
    echo
}


if [[ $# -lt 3 ]]; then

    usage

    exit 2
fi


IMAGE="$1"
CONTAINER_NAME="$2"
NETWORK_MODE="$3"
shift 3

PORT_MAPPINGS=("$@")
DOCKER_NETWORK_ARGS=()
PORT_BINDING_KEYS=()
PORT_BINDING_HOST_PORTS=()


case "$NETWORK_MODE" in
    host)
        if [[ ${#PORT_MAPPINGS[@]} -ne 0 ]]; then
            echo "[ERROR] Port mappings cannot be used with host network mode." >&2
            usage
            exit 2
        fi

        DOCKER_NETWORK_ARGS=(--network host)
        ;;

    port)
        if [[ ${#PORT_MAPPINGS[@]} -eq 0 ]]; then
            echo "[ERROR] Port mode requires at least one HOST_PORT:CONTAINER_PORT mapping." >&2
            usage
            exit 2
        fi

        DOCKER_NETWORK_ARGS=(--network bridge)

        for mapping in "${PORT_MAPPINGS[@]}"; do
            if [[ ! "$mapping" =~ ^[1-9][0-9]*:[1-9][0-9]*(/(tcp|udp|sctp))?$ ]]; then
                echo "[ERROR] Invalid port mapping: $mapping" >&2
                echo "        Expected: HOST_PORT:CONTAINER_PORT[/tcp|udp|sctp]" >&2
                exit 2
            fi

            host_port="${mapping%%:*}"
            container_spec="${mapping#*:}"
            container_port="${container_spec%%/*}"
            protocol="tcp"

            if [[ "$container_spec" == */* ]]; then
                protocol="${container_spec##*/}"
            fi

            if (( host_port > 65535 || container_port > 65535 )); then
                echo "[ERROR] Port must be between 1 and 65535: $mapping" >&2
                exit 2
            fi

            DOCKER_NETWORK_ARGS+=(--publish "$mapping")
            PORT_BINDING_KEYS+=("${container_port}/${protocol}")
            PORT_BINDING_HOST_PORTS+=("$host_port")
        done
        ;;

    *)
        echo "[ERROR] Unknown network mode: $NETWORK_MODE" >&2
        echo "        Expected: host or port" >&2
        usage
        exit 2
        ;;
esac

configure_user_home


echo
echo "==================================================================="
echo "[INFO] Running host-side initialization"
echo "==================================================================="
echo

echo "Image:"
echo "  $IMAGE"

echo
echo "Container:"
echo "  $CONTAINER_NAME"

echo
echo "Network mode:"
echo "  $NETWORK_MODE"

if [[ "$NETWORK_MODE" == "port" ]]; then
    echo
    echo "Port mappings:"
    printf '  %s\n' "${PORT_MAPPINGS[@]}"
fi

echo


# =============================================================================
# 2. 创建 /home/<目录名>
# =============================================================================

if [[ ! -d "$USER_HOME" ]]; then

    echo "[INFO] Creating directory:"
    echo "       $USER_HOME"

    mkdir -p "$USER_HOME"

else

    echo "[INFO] Directory already exists:"
    echo "       $USER_HOME"

fi


# =============================================================================
# 3. 同步代理解析器与生成的代理配置
# =============================================================================

if [[ ! -f "$RESOLVE_DIR/resolve_proxy_ip.sh" ]]; then
    echo "[ERROR] 缺少 $RESOLVE_DIR/resolve_proxy_ip.sh，请同步完整 scripts/ 目录。" >&2
    exit 1
fi
# 重跑已部署的 create-container.sh 时，源和目标可能是同一文件。
if [[ ! "$RESOLVE_DIR/resolve_proxy_ip.sh" -ef "$USER_HOME/resolve_proxy_ip.sh" ]]; then
    cp -- "$RESOLVE_DIR/resolve_proxy_ip.sh" "$USER_HOME/resolve_proxy_ip.sh"
fi
chmod 755 "$USER_HOME/resolve_proxy_ip.sh"

export PROXY_CACHE="${PROXY_CACHE:-$RESOLVE_DIR/.proxy_ip}"
PROXY_ENDPOINT=''
if [[ "$AFD_ALLOW_NO_PROXY" != 1 ]]; then
    PROXY_ENDPOINT="$(bash "$RESOLVE_DIR/resolve_proxy_ip.sh" --quiet)" || exit 1
    if [[ "$NETWORK_MODE" == port && "${PROXY_ENDPOINT%:*}" == 127.* ]]; then
        echo '[ERROR] bridge 容器无法使用宿主机的127.x隧道；请使用host网络或显式指定容器可达的 PROXY_IP。' >&2
        exit 1
    fi
fi

# 模板带版本号；旧版、v1/v2和配置变化均会升级，已有内容先备份。
_proxy_tmp="$(umask 077; mktemp "${PROXY_FILE}.XXXXXX")"
{
    printf '#!/usr/bin/env bash\nAFD_PROXY_TEMPLATE_VERSION=3\n'
    printf '_afd_proxy_cache_default=%q\n' "$PROXY_CACHE"
    printf 'export PROXY_CACHE="${PROXY_CACHE:-$_afd_proxy_cache_default}"\n'
    printf '_afd_proxy_fallback=%q\n' "$PROXY_ENDPOINT"
    cat <<'AFD_PROXY_EOF'
# 每次加载重新解析；显式覆盖也必须经过同一解析器校验。
_afd_generated_clear()
{
    ip_addr=''
    unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY PIP_PROXY
    unset AFD_PROXY_ENDPOINT AFD_PROXY_PORT
}
_afd_generated_setup()
{
    local here endpoint='' remaining started=$SECONDS budget="${AFD_RESOLVE_DEADLINE:-15}"
    here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || return 1
    endpoint="$(bash "$here/resolve_proxy_ip.sh" --quiet)" || endpoint=''
    if [[ -z "$endpoint" && -z "${PROXY_IP:-}" && -z "${PROXY_PORT:-}" && -n "$_afd_proxy_fallback" ]]; then
        if [[ "$budget" =~ ^[1-9][0-9]{0,4}$ ]] && (( budget <= 86400 )); then
            remaining=$(( budget - (SECONDS - started) ))
            if (( remaining > 0 )) && bash "$here/resolve_proxy_ip.sh" \
                    --deadline "$remaining" --check "$_afd_proxy_fallback" --quiet; then
                endpoint="$_afd_proxy_fallback"
            fi
        fi
    fi
    [[ -n "$endpoint" ]] || return 1
    export ip_addr="${endpoint%:*}"
    export AFD_PROXY_PORT="${endpoint##*:}" AFD_PROXY_ENDPOINT="$endpoint"
export http_proxy="http://p_atlas:proxy%40123@${AFD_PROXY_ENDPOINT}"
    export https_proxy="$http_proxy" HTTP_PROXY="$http_proxy" HTTPS_PROXY="$http_proxy"
    export PIP_PROXY="$http_proxy"
    export no_proxy="127.0.0.1,localhost,local,.local" NO_PROXY="127.0.0.1,localhost,local,.local"
    export GIT_SSL_NO_VERIFY=1
}
_afd_generated_trace=0
if [[ "$-" == *x* ]]; then
    set +x
    _afd_generated_trace=1
fi
if _afd_generated_setup; then
    _afd_generated_status=0
else
    _afd_generated_clear
    echo '[afd-proxy] 代理解析及 fallback 均失败，已清空代理环境变量。' >&2
    _afd_generated_status=1
fi
unset -f _afd_generated_setup _afd_generated_clear
unset _afd_proxy_fallback _afd_proxy_cache_default
if [[ "$_afd_generated_trace" == 1 ]]; then
    unset _afd_generated_trace
    set -x
else
    unset _afd_generated_trace
fi
if [[ "$_afd_generated_status" == 0 ]]; then
    unset _afd_generated_status
    return 0 2>/dev/null || exit 0
fi
unset _afd_generated_status
return 1 2>/dev/null || exit 1
AFD_PROXY_EOF
} > "$_proxy_tmp"
if [[ -f "$PROXY_FILE" ]] && cmp -s -- "$_proxy_tmp" "$PROXY_FILE"; then
    rm -- "$_proxy_tmp"
else
    if [[ -f "$PROXY_FILE" ]]; then
        cp -p -- "$PROXY_FILE" "${PROXY_FILE}.bak.$(date +%Y%m%d_%H%M%S).$$"
    fi
    chmod 600 "$_proxy_tmp"
    mv -- "$_proxy_tmp" "$PROXY_FILE"
fi
chmod 600 "$PROXY_FILE"

# =============================================================================
# 4. Host 当前脚本加载 proxy
# =============================================================================

_load_proxy_file
export GIT_SSL_NO_VERIFY=1
echo "[INFO] Proxy endpoint: ${AFD_PROXY_ENDPOINT:-<offline>}"


# =============================================================================
# 5. 将当前脚本复制到 /home/<目录名>
# =============================================================================
#
# 后面通过：
#
#   --volume=/home:/home
#
# 所以：
#
# Host:
#   /home/<目录名>/create-container.sh
#
# Container:
#   /home/<目录名>/create-container.sh
#
# 对应同一个文件。
#
# =============================================================================

CURRENT_SCRIPT="$(readlink -f "$0")"


if [[ "$CURRENT_SCRIPT" != "$SCRIPT_PATH" ]]; then

    echo
    echo "[INFO] Copying script to:"
    echo "       $SCRIPT_PATH"

    cp "$CURRENT_SCRIPT" "$SCRIPT_PATH"
    chmod +x "$SCRIPT_PATH"

else

    chmod +x "$SCRIPT_PATH"

fi

# 同步离线 GSM8K 资源到 /home 的共享目录，供复制后的容器初始化脚本使用。
RESOURCE_SOURCE_DIR="$(dirname -- "$CURRENT_SCRIPT")"
DATA_SOURCE_DIR="$RESOURCE_SOURCE_DIR/../datasets"
if [[ -f "$RESOURCE_SOURCE_DIR/datasets/gsm8k.manifest.json" ]]; then
    DATA_SOURCE_DIR="$RESOURCE_SOURCE_DIR/datasets"
fi
for resource in install_gsm8k.sh datasets/gsm8k.zip datasets/gsm8k.manifest.json datasets/GSM8K.LICENSE; do
    case "$resource" in
        datasets/*) resource_source="$DATA_SOURCE_DIR/${resource#datasets/}" ;;
        *) resource_source="$RESOURCE_SOURCE_DIR/$resource" ;;
    esac
    resource_target="$USER_HOME/$resource"
    if [[ ! -f "$resource_source" ]]; then
        echo "[ERROR] 缺少内置 GSM8K 资源：$resource_source；请同步完整 shell-utils 仓库。" >&2
        exit 1
    fi
    if [[ ! "$resource_source" -ef "$resource_target" ]]; then
        mkdir -p -- "$(dirname -- "$resource_target")"
        cp -- "$resource_source" "$resource_target"
    fi
done
chmod +x "$USER_HOME/install_gsm8k.sh"
echo "[INFO] 内置 GSM8K 数据包及部署脚本已同步到 $USER_HOME"


# =============================================================================
# 6. 检查 Docker
# =============================================================================

if ! command -v docker >/dev/null 2>&1; then

    echo
    echo "[ERROR] docker is not installed or not in PATH."

    exit 1

fi


# =============================================================================
# 7. 检查镜像
# =============================================================================

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then

    echo
    echo "[ERROR] Docker image does not exist:"
    echo "        $IMAGE"

    echo
    echo "Please pull or load the image first."

    exit 1

fi


# =============================================================================
# 8. 创建 / 启动容器
# =============================================================================

if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then

    echo
    echo "[INFO] Container already exists:"
    echo "       $CONTAINER_NAME"


    ACTUAL_NETWORK_MODE="$(
        docker inspect \
            -f '{{.HostConfig.NetworkMode}}' \
            "$CONTAINER_NAME"
    )"

    echo "[INFO] Existing container network mode: $ACTUAL_NETWORK_MODE"

    if [[ "$NETWORK_MODE" == "host" && "$ACTUAL_NETWORK_MODE" != "host" ]]; then
        echo "[ERROR] Existing container does not use host network mode." >&2
        echo "        Docker cannot change the network mode of an existing container." >&2
        echo "        Remove or rename the existing container, then run this script again." >&2
        exit 1
    fi

    if [[ "$NETWORK_MODE" == "port" && "$ACTUAL_NETWORK_MODE" != "bridge" ]]; then
        echo "[ERROR] Existing container does not use bridge network mode." >&2
        echo "        Docker cannot change the network mode of an existing container." >&2
        echo "        Remove or rename the existing container, then run this script again." >&2
        exit 1
    fi

    if [[ "$NETWORK_MODE" == "port" ]]; then
        for index in "${!PORT_BINDING_KEYS[@]}"; do
            binding_key="${PORT_BINDING_KEYS[$index]}"
            expected_host_port="${PORT_BINDING_HOST_PORTS[$index]}"
            actual_host_port="$(
                docker inspect \
                    -f "{{with index .HostConfig.PortBindings \"${binding_key}\"}}{{(index . 0).HostPort}}{{end}}" \
                    "$CONTAINER_NAME"
            )"

            if [[ "$actual_host_port" != "$expected_host_port" ]]; then
                echo "[ERROR] Existing container port mapping does not match." >&2
                echo "        Requested: ${expected_host_port}:${binding_key}" >&2
                echo "        Existing host port: ${actual_host_port:-not published}" >&2
                echo "        Docker cannot add or change published ports on an existing container." >&2
                echo "        Remove or rename the existing container, then run this script again." >&2
                exit 1
            fi
        done
    fi


    RUNNING="$(
        docker inspect \
            -f '{{.State.Running}}' \
            "$CONTAINER_NAME"
    )"


    if [[ "$RUNNING" == "true" ]]; then

        echo "[INFO] Container is already running."
        echo "[INFO] Skip docker run."

    else

        echo "[INFO] Container is stopped."
        echo "[INFO] Starting container..."

        docker start "$CONTAINER_NAME" >/dev/null

        echo "[INFO] Container started."

    fi

else

    echo
    echo "[INFO] Creating container:"
    echo "       $CONTAINER_NAME"
    echo


    docker run \
        --name "$CONTAINER_NAME" \
        --env "AFD_HOME_NAME=$AFD_HOME_NAME" \
        --runtime=runc \
        --user root \
        --interactive \
        --tty \
        --detach \
        "${DOCKER_NETWORK_ARGS[@]}" \
        --pid=host \
        --privileged=true \
        --shm-size=2g \
        \
        --device=/dev/davinci_manager \
        --device=/dev/hisi_hdc \
        --device=/dev/ummu \
        --device=/dev/uburma \
        \
        --device=/dev/davinci0 \
        --device=/dev/davinci1 \
        --device=/dev/davinci2 \
        --device=/dev/davinci3 \
        --device=/dev/davinci4 \
        --device=/dev/davinci5 \
        --device=/dev/davinci6 \
        --device=/dev/davinci7 \
        \
        --volume=/usr/local/Ascend/driver:/usr/local/Ascend/driver \
        --volume=/usr/local/Ascend/firmware:/usr/local/Ascend/firmware \
        \
        --volume=/root/host:/root/host \
        \
        --volume=/usr/local/sbin/npu-smi:/usr/local/sbin/npu-smi \
        --volume=/usr/local/sbin:/usr/local/sbin \
        --volume=/usr/local/dcmi:/usr/local/dcmi \
        \
        --volume=/var/log/npu:/usr/slog \
        \
        --volume=/mnt:/mnt \
        --volume=/data:/data \
        --volume=/home:/home \
        \
        --volume=/etc/hccl_rootinfo.json:/etc/hccl_rootinfo.json \
        --volume=/etc/hccl_topo.json:/etc/hccl_topo.json \
        \
        --volume=/etc/hixlep:/etc/hixlep \
        \
        --volume=/usr/lib64:/usr/lib64 \
        \
        "$IMAGE" \
        bash


    echo
    echo "[INFO] Container created successfully."

fi


# =============================================================================
# 9. 打印容器状态
# =============================================================================

echo
echo "[INFO] Container status:"

docker ps \
    --filter "name=^/${CONTAINER_NAME}$" \
    --format "table {{.Names}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}"

if [[ "$NETWORK_MODE" == "port" ]]; then
    echo
    echo "[INFO] Published ports:"
    docker port "$CONTAINER_NAME"
fi


# =============================================================================
# 10. 进入 Container 模式
# =============================================================================

echo
echo "==================================================================="
echo "[INFO] Entering container: $CONTAINER_NAME"
echo "[INFO] Proxy IP: ip_addr=$ip_addr"
echo "==================================================================="
echo


exec docker exec \
    --user root \
    --env "AFD_HOME_NAME=$AFD_HOME_NAME" \
    --env "AFD_ALLOW_NO_PROXY=$AFD_ALLOW_NO_PROXY" \
    --env "PROXY_CACHE=$PROXY_CACHE" \
    -it \
    "$CONTAINER_NAME" \
    bash "$SCRIPT_PATH" --inside-container

