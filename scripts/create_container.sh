#!/usr/bin/env bash
# 用途：在宿主机创建/启动 Ascend Docker 容器，部署工具并初始化容器 shell。
# 执行位置：Linux Ascend 宿主机，当前目录为完整 shell-utils 仓库根目录。
# 前提：Git 和 Docker 可用、本地镜像已加载、脚本列出的 NPU 设备及挂载路径存在。
# 使用示例（先将 IMAGE 替换为实际本地镜像名）：
#   IMAGE='your-local-ascend-image:tag'
#   AFD_HOME_NAME=my_afd bash scripts/create_container.sh "$IMAGE" my-afd host
#   AFD_HOME_NAME=my_afd bash scripts/create_container.sh "$IMAGE" my-afd port 2222:22 18000:18000
# AFD_HOME_NAME 选择 /home 下的目录；未设置时交互输入，回车使用 s00988495。
# 工具克隆到 /home/<目录名>/shell-utils/，支持 git pull；已有 Git 仓库不自动更新。
# 旧无 .git 目录会先整体备份；代理凭据/缓存迁移，脚本本地修改留在备份中供合并。
# AFD_SHELL_UTILS_REPO 可覆盖 origin URL；默认使用 Pingzii/shell-utils 的 main。
# 代理默认需要可用；AFD_ALLOW_NO_PROXY=1 允许代理配置失败后继续（仍会尝试加载代理）。
# 结果：创建/启动容器并初始化；--no-enter或无TTY时完成后返回，否则进入交互shell。
# 所选目录下还会生成 afd_serve_A.sh、afd_serve_F.sh、aisbench_run.sh 三个可执行转发入口。
# 容器内示例：cd /home/my_afd; bash afd_serve_F.sh（另开终端启动 A）。
# 不 clone 或编译 AFD 推理栈；--inside-container 是脚本内部入口。
#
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
#   2. 准备代理（三层，只有一份实现）：
#        /home/<目录名>/shell-utils/scripts/proxy.sh            实现（解析/凭据/pip/git/TLS）
#        /home/<目录名>/shell-utils/scripts/resolve_proxy_ip.sh 地址解析器
#        /home/<目录名>/proxy.sh                        10 行转发壳（本脚本生成）
#      已有 Git 工作区中的实现保持不动；旧文件副本先整体备份迁移。
#      旧的"写死 IP"版 /home/<目录名>/proxy.sh 会先备份再换成壳。
#   3. source proxy.sh
#   4. 创建 / 启动 Docker 容器
#   5. docker run / docker exec 透传调用者显式设置的 PROXY_*（含 PROXY_PASSWORD）
#   6. 调用本脚本的 container 模式
#
# Container 侧：
#   1. source /home/<目录名>/proxy.sh（失败只告警，不中断初始化）
#   2. 配置 pip 阿里云源
#   3. 配置 git proxy（复用 proxy.sh 解析出的 $http_proxy，不写死口令）
#   4. TLS（http.sslVerify / GIT_SSL_NO_VERIFY / CMAKE_TLS_VERIFY）由 proxy.sh 按
#      PROXY_INSECURE_SSL 决定，本脚本不再无条件关闭校验
#   5. 配置 /root/.bashrc
#   6. 设置 alias:
#        glog='git log --oneline -5'
#        plog='cd ~/ascend/log/debug/plog'
#        plogls='ls -lht ~/ascend/log/debug/plog | head -30'
#        plogerr='grep -iE "ERROR|kernel|kernel_name|operator|\bOOM\b|hccl"'
#        ais='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench'
#        ais_vllm_api='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench/benchmark/configs/models/vllm_api'
#   7. 自动 cd /home/<目录名>
#   8. 进入交互式 bash
#
# 凭据：首次在交互终端里 source 一次 /home/<目录名>/shell-utils/scripts/proxy.sh
# （密码隐藏输入，存 .proxy_auth, 600），之后宿主和容器都不用再输。
# 非交互环境用 PROXY_PASSWORD=<密码> 传入（不会被落盘）。
#
# 本脚本不负责：
#   - clone vLLM
#   - clone vLLM-Ascend
#   - clone afd-plugin
#   - 编译上述仓库
#
# =============================================================================

set -euo pipefail

# --no-enter initializes the container and returns, including without a TTY.
AFD_CONTAINER_NO_ENTER="${AFD_CONTAINER_NO_ENTER:-0}"
_afd_args=()
for _afd_arg in "$@"; do
    if [[ "$_afd_arg" == --no-enter ]]; then
        AFD_CONTAINER_NO_ENTER=1
    else
        _afd_args+=("$_afd_arg")
    fi
done
set -- "${_afd_args[@]}"
export AFD_CONTAINER_NO_ENTER
unset _afd_arg _afd_args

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

# 代理地址不在本脚本里解析：$PROXY_FILE 只是一个"转发壳"，真正的解析/认证/TLS
# 都在 <USER_HOME>/shell-utils/scripts/proxy.sh（实现）里，由它调同目录的
# resolve_proxy_ip.sh 取 HOST:PORT（隧道场景是 18080，不是 8080）。
# 启动时不再探测代理，避免把 15s 的解析预算花在建容器之前。
RESOLVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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

# 在共享工作目录提供快捷入口；每次执行转发到仓库脚本，参数和环境保持原样。
_install_workspace_launchers()
{
    local name='' impl='' launcher='' temporary='' backup=''
    for name in afd_serve_A.sh afd_serve_F.sh aisbench_run.sh; do
        impl="$USER_HOME/shell-utils/scripts/$name"
        launcher="$USER_HOME/$name"
        if [[ ! -f "$impl" ]]; then
            echo "[ERROR] 缺少 $impl，请先更新 shell-utils 仓库。" >&2
            return 1
        fi
        if [[ -d "$launcher" && ! -L "$launcher" ]]; then
            echo "[ERROR] 快捷入口路径被目录占用：$launcher；未覆盖。" >&2
            return 1
        fi
        temporary="$(mktemp "$USER_HOME/.${name}.tmp.XXXXXXXX")" || return 1
        {
            printf '#!/usr/bin/env bash\n# AFD_WORKSPACE_LAUNCHER=1\n'
            printf '# 用途：转发到 shell-utils/scripts/%s，使用当前仓库版本。\n' "$name"
            printf '# 使用示例（在容器内、所选工作目录执行）：\n'
            if [[ "$name" == aisbench_run.sh ]]; then
                printf '#   bash %s accuracy --port 18000\n#   bash %s perf --port 18000 --input-len 4096 --output-len 512\n' "$name" "$name"
            else
                printf '#   bash %s\n#   bash %s --enforce-eager\n' "$name" "$name"
                printf '# AFD 先启动 F，再启动 A；参数和环境变量与仓库入口完全相同。\n'
            fi
            cat <<'EOF'
set -euo pipefail
entry_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
entry_name="${BASH_SOURCE[0]##*/}"
impl="$entry_dir/shell-utils/scripts/$entry_name"
if [[ ! -f "$impl" ]]; then
    echo "[ERROR] 找不到仓库脚本：$impl；请检查 shell-utils 目录。" >&2
    exit 1
fi
exec bash "$impl" "$@"
EOF
        } > "$temporary" || return 1
        chmod 755 "$temporary" || return 1
        if [[ -f "$launcher" && ! -L "$launcher" ]] && cmp -s "$temporary" "$launcher"; then
            rm -f -- "$temporary"
            continue
        fi
        if [[ -e "$launcher" || -L "$launcher" ]]; then
            backup="$(mktemp "$launcher.bak.XXXXXXXX")" || return 1
            cp -a -- "$launcher" "$backup" || return 1
            echo "[INFO] 原有入口已备份：$backup"
        fi
        mv -T -- "$temporary" "$launcher" || return 1
        echo "[INFO] 工作目录入口已就绪：$launcher"
    done
}

# 打印 Git 配置里的代理 URL 时脱敏：口令不能出现在终端/日志里
# （proxy.sh 自己的输出已经脱敏，这里以前是漏的）。
_redact_cred()
{
    sed -E 's#(https?://)[^@/]*@#\1***@#'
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
    _install_workspace_launchers || exit 1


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

    # 本脚本是 set -euo pipefail 跑的：proxy 解析失败（容器里没有 SSH_CLIENT，
    # 隧道没起、缓存过期都会失败）不能把整个初始化带走，否则 .bashrc/别名/cd
    # 全都不写，容器看起来起得来其实没环境。
    # shellcheck disable=SC1090
    if ! source "$PROXY_FILE"; then
        echo "[WARN] 容器内解析不到代理，跳过 git 代理配置（pip 镜像照常配置）。" >&2
        echo "       需要代理时：宿主机确认 IPOP/隧道可用；或 docker exec -e PROXY_IP=<绿区IP> … 重进。" >&2
        ip_addr=''
    fi

    echo "[INFO] ip_addr=${ip_addr:-<none>} endpoint=${AFD_PROXY_ENDPOINT:-<none>}"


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

    # 直接复用 proxy.sh 解析好的 $http_proxy：地址、端口（隧道可能是 18080）、
    # URL 编码都只有一份来源，也不会把口令写死在本脚本里。
    if [[ -n "${http_proxy:-}" ]]; then
        echo "[INFO] Git proxy policy is owned by proxy.sh（${AFD_PROXY_ENDPOINT:-unknown}）"
    else
        echo "[WARN] 没有 http_proxy，跳过 git 代理配置。" >&2
    fi

    # TLS 不再在这里无条件关闭：proxy.sh 已按 PROXY_INSECURE_SSL 写好
    # http.sslVerify / GIT_SSL_NO_VERIFY / CMAKE_TLS_VERIFY，再写一遍会把
    # PROXY_INSECURE_SSL=0 的意图盖掉。要关校验就设 PROXY_INSECURE_SSL=1（默认）。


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

    echo "[INFO] Writing /root/.bashrc configuration..."

    cat >> "$BASHRC" <<EOF

# >>> afd-container-env >>>

export AFD_HOME_NAME="$AFD_HOME_NAME"

# ============================================================================
# Proxy
# ============================================================================

if [[ -f "$PROXY_FILE" ]]; then
    source "$PROXY_FILE"
fi

# TLS 由 proxy.sh 按 PROXY_INSECURE_SSL 决定，这里不要硬写 GIT_SSL_NO_VERIFY。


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
# GSM8K 脚本运行时会按实际安装路径同步更新这两个别名。
alias ais='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench'
alias ais_vllm_api='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench/benchmark/configs/models/vllm_api'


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

    alias ais='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench'
    alias ais_vllm_api='cd /usr/local/python3.11.10/lib/python3.11/site-packages/ais_bench/benchmark/configs/models/vllm_api'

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
    echo "Proxy:"
    echo "  ip_addr=${ip_addr:-<none>}"
    echo "  endpoint=${AFD_PROXY_ENDPOINT:-<none>}"
    echo "  impl=$USER_HOME/shell-utils/scripts/proxy.sh"

    echo
    echo "pip index:"
    pip3 config get global.index-url || true

    echo
    echo "pip trusted-host:"
    pip3 config get global.trusted-host || true

    echo
    echo "git http.proxy:"
    git config --global --get http.proxy 2>/dev/null | _redact_cred || true

    echo
    echo "git https.proxy:"
    git config --global --get https.proxy 2>/dev/null | _redact_cred || true

    echo
    echo "git http.sslVerify:"
    git config --global --get http.sslVerify || true

    echo
    echo "GIT_SSL_NO_VERIFY:"
    echo "  ${GIT_SSL_NO_VERIFY:-<unset>}"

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
    alias ais ais_vllm_api

    echo
    echo "Current directory:"
    pwd

    echo
    echo "==================================================================="
    echo


    # =========================================================================
    # 9. 进入交互式 bash
    # =========================================================================

    if [[ "$AFD_CONTAINER_NO_ENTER" == 1 || ! -t 0 || ! -t 1 ]]; then
        echo '[DONE] Container initialized; no interactive shell was requested.'
        exit 0
    fi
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
    echo "    bash $0 <IMAGE> <CONTAINER_NAME> host [--no-enter]"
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
# 3. 准备代理：实现 + 解析器 + 转发壳
# =============================================================================
#
# 只有一份实现：<USER_HOME>/shell-utils/scripts/proxy.sh
#   - 地址解析、凭据、pip/git 配置、TLS 策略都在里面；
#   - 同目录的 resolve_proxy_ip.sh 负责 SSH_CLIENT → 隧道 → 缓存 的解析。
#
# $PROXY_FILE（<USER_HOME>/proxy.sh）只是一个 10 行转发壳：
# 容器里的 /root/.bashrc、host 侧脚本都可以 source 它，换实现时 export
# AFD_PROXY_IMPL=... 即可，不用改所有调用点。
#
# 本脚本 **不再** 把口令/地址生成进 proxy.sh：以前那样会和手写的 proxy.sh
# 形成两份互相覆盖的实现（谁最后跑谁赢），也是"密码落盘"的来源。
#
# =============================================================================


# 部署真实 Git 仓库；旧文件副本整体备份迁移，已有 Git 工作区保持不动。
_install_shell_utils()
{
    local root='' candidate target="${USER_HOME}/shell-utils"
    local repo="${AFD_SHELL_UTILS_REPO:-https://github.com/Pingzii/shell-utils.git}"
    local top='' clone_from='' staging='' backup_dir='' backup='' name=''

    command -v git >/dev/null 2>&1 || {
        echo '[ERROR] 部署 shell-utils 需要 git，请先安装。' >&2
        return 1
    }

    # 已有真实仓库保持原状，不自动 pull 或覆盖工作区。
    if [[ -e "$target/.git" || -L "$target/.git" ]]; then
        top="$(git -C "$target" rev-parse --show-toplevel 2>/dev/null)" || top=''
        if [[ -z "$top" || "$(cd "$top" 2>/dev/null && pwd -P)" != "$(cd "$target" && pwd -P)" ]]; then
            echo "[ERROR] $target/.git 无效，请检查后重试；未覆盖目录。" >&2
            return 1
        fi
        RESOLVE_DIR="$target/scripts"
        echo "[INFO] shell-utils Git 仓库已就绪：$target（本地修改保留，不自动更新）"
        return 0
    fi

    for candidate in "$RESOLVE_DIR" "$RESOLVE_DIR/.." "$RESOLVE_DIR/shell-utils"; do
        if [[ -f "$candidate/scripts/create_container.sh" &&
              -f "$candidate/scripts/proxy.sh" &&
              -f "$candidate/scripts/resolve_proxy_ip.sh" ]]; then
            root="$(cd "$candidate" && pwd -P)" || return 1
            break
        fi
    done

    # 本地已有 main 时离线克隆，避免为首次配置代理提前引入网络依赖。
    clone_from="$repo"
    if [[ -n "$root" ]]; then
        top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" || top=''
        if [[ -n "$top" && "$(cd "$top" 2>/dev/null && pwd -P)" == "$root" ]] &&
            git -C "$root" show-ref --verify --quiet refs/heads/main; then
            clone_from="$root"
        elif [[ "${AFD_ALLOW_NO_PROXY:-0}" != 1 ]]; then
            echo '[INFO] 本地只有文件副本，先加载其代理配置，再从远程克隆 Git 仓库。'
            # shellcheck disable=SC1090
            source "$root/scripts/proxy.sh" ||
                echo '[WARN] 代理加载失败；仍尝试使用已有 Git 配置访问仓库。' >&2
        fi
    fi

    mkdir -p "$USER_HOME" || return 1
    staging="$(mktemp -d "${USER_HOME}/.shell-utils-clone.XXXXXXXX")" || return 1
    if ! git clone --no-hardlinks --branch main -- "$clone_from" "$staging"; then
        echo "[ERROR] 克隆失败，原目录未替换。请检查网络/代理或 AFD_SHELL_UTILS_REPO；临时目录：$staging" >&2
        return 1
    fi
    git -C "$staging" remote set-url origin "$repo" || return 1

    # Git 不跟踪凭据/缓存；优先保留目标目录的当前布局，再兼容旧布局及本地源目录。
    for name in .proxy_auth .proxy_ip; do
        for candidate in "$target/scripts/$name" "$target/$name" \
                         "${root:-$target}/scripts/$name" "${root:-$target}/$name"; do
            [[ -f "$candidate" ]] || continue
            cp -p -- "$candidate" "$staging/scripts/$name" || return 1
            if [[ "$name" == .proxy_auth ]]; then
                chmod 600 "$staging/scripts/$name" || return 1
            fi
            break
        done
    done

    # 克隆与凭据准备全部成功后才切换目录；旧文件和本地修改完整保留在备份里。
    if [[ -e "$target" || -L "$target" ]]; then
        backup_dir="$(mktemp -d "${USER_HOME}/shell-utils.backup.XXXXXXXX")" || return 1
        backup="$backup_dir/shell-utils"
        mv -T -- "$target" "$backup" || return 1
    fi
    if ! mv -T -- "$staging" "$target"; then
        if [[ -n "$backup" ]]; then
            mv -T -- "$backup" "$target" ||
                echo "[ERROR] 自动恢复失败，请从 $backup 恢复原目录。" >&2
        fi
        echo "[ERROR] 部署失败，克隆目录保留在：$staging" >&2
        return 1
    fi

    RESOLVE_DIR="$target/scripts"
    echo "[INFO] shell-utils Git 仓库已就绪：$target"
    echo "[INFO] 后续更新：git -C \"$target\" pull --ff-only"
    if [[ -n "$backup" ]]; then
        echo "[INFO] 旧目录已完整备份：$backup；本地脚本修改请对比后合并。"
    fi
}

_install_shell_utils || exit 1
_install_workspace_launchers || exit 1

_install_file()   # _install_file <src> <dst> <mode> <label>
{
    local src="${1:-}" dst="${2:-}" mode="${3:-644}" label="${4:-file}"
    local src_real='' dst_real=''

    if [[ ! -f "$src" ]]; then
        echo "[WARN] 找不到${label}源文件：$src" >&2
        return 1
    fi

    src_real="$(readlink -f "$src" 2>/dev/null || echo "$src")"
    dst_real="$(readlink -f "$dst" 2>/dev/null || true)"

    # 同一文件时 cp 会报 "are the same file" 并让 set -e 直接退出
    # （脚本把自己复制到 /home/<目录名> 之后再运行就会走到这里）。
    if [[ -n "$dst_real" && "$src_real" == "$dst_real" ]]; then
        echo "[INFO] ${label}已在位：$dst"
        return 0
    fi

    # 内容不同才动它，且先备份：解析器这类文件是允许升级的。
    if [[ -f "$dst" ]]; then
        if cmp -s "$src_real" "$dst"; then
            echo "[INFO] ${label}内容一致，跳过：$dst"
            return 0
        fi
        cp -f "$dst" "${dst}.bak_$(date +%Y%m%d%H%M%S)" 2>/dev/null \
            && echo "[INFO] ${label}旧版本已备份（${dst}.bak_*）"
    fi

    mkdir -p "$(dirname "$dst")"
    cp -f "$src_real" "$dst" || {
        echo "[ERROR] 安装${label}失败：$src → $dst" >&2
        return 1
    }
    chmod "$mode" "$dst"
    echo "[INFO] ${label}已安装：$dst"
    return 0
}

_install_proxy_impl()
{
    local src="${RESOLVE_DIR}/proxy.sh"
    local impl="${USER_HOME}/shell-utils/scripts/proxy.sh"

    if [[ -f "$impl" ]]; then
        echo "[INFO] 代理实现已存在，保持不动："
        echo "       $impl"
        echo "       升级：手工对比替换（本脚本不覆盖已有实现）"
        return 0
    fi
    if [[ ! -f "$src" ]]; then
        echo "[ERROR] 找不到代理实现：$impl 不存在，同目录也没有 proxy.sh（$src）" >&2
        echo "        请把 proxy.sh 与 create_container.sh 放在一起再运行。" >&2
        return 1
    fi
    if grep -q '^_afd_proxy_impl=' "$src"; then
        echo "[ERROR] 同目录的 proxy.sh 只是转发壳，不是实现。" >&2
        echo "        请把真正的 proxy.sh 放到 ${USER_HOME}/shell-utils/scripts/ 后再运行。" >&2
        return 1
    fi
    _install_file "$src" "$impl" 644 '代理实现'
}

_install_resolver()
{
    local src="${RESOLVE_DIR}/resolve_proxy_ip.sh"
    local dst="${USER_HOME}/shell-utils/scripts/resolve_proxy_ip.sh"

    # 脚本被复制到 /home/<目录名>/ 之后再运行时，RESOLVE_DIR 里未必还有解析器
    # （它已经装在 shell-utils/ 里了），此时把 dst 当源，等价于"已在位"。
    [[ -f "$src" ]] || src="$dst"
    _install_file "$src" "$dst" 755 'IP resolver'
}

_write_proxy_shim()
{
    local impl="${USER_HOME}/shell-utils/scripts/proxy.sh"

    cat > "$PROXY_FILE" <<EOF
#!/usr/bin/env bash
# 由 create_container.sh 生成：只做转发，实现见 ${impl}
# 换实现：export AFD_PROXY_IMPL=/path/to/proxy.sh，不要改本文件。
_afd_proxy_impl="\${AFD_PROXY_IMPL:-${impl}}"
if [[ -f "\$_afd_proxy_impl" ]]; then
    # shellcheck disable=SC1090
    source "\$_afd_proxy_impl"
else
    echo "[ERROR] 找不到代理实现：\$_afd_proxy_impl" >&2
    echo "[ERROR] 请把 proxy.sh 放到 \$(dirname "\$_afd_proxy_impl") 里，或设 AFD_PROXY_IMPL 指向它。" >&2
    return 1 2>/dev/null || exit 1
fi
EOF
    chmod 600 "$PROXY_FILE"
    echo "[INFO] 转发壳已写入：$PROXY_FILE"
}

echo
echo "[INFO] Preparing proxy (impl + resolver + shim)..."

_install_proxy_impl || exit 1
_install_resolver || true

if [[ -f "$PROXY_FILE" ]] \
    && ! grep -q '^_afd_proxy_impl=' "$PROXY_FILE"; then

    _bak="${PROXY_FILE}.bak_$(date +%Y%m%d%H%M%S)"
    echo "[INFO] $PROXY_FILE 是旧格式（自己实现解析/写死 IP），改为转发壳"
    if cp -f "$PROXY_FILE" "$_bak"; then
        echo "[INFO] 原文件已备份：$_bak"
    else
        echo "[WARN] 旧文件备份失败，仍然继续（原内容会丢）" >&2
    fi
    unset _bak

fi

_write_proxy_shim


# =============================================================================
# 3.1 PROXY_IP / PROXY_PORT 显式覆盖（可选）
# =============================================================================
#
# 默认不用设：实现会按 SSH 来源 IP → 127.0.0.1:18080 隧道 → 缓存 自动解析。
# 需要时 export 一下（docker exec 不继承宿主机 shell 变量，容器里要单独传）：
#
#   PROXY_IP=<当前绿区IP> bash create_container.sh ...
#   PROXY_IP=<IP> PROXY_PORT=18080 bash create_container.sh ...
#
# =============================================================================

if [[ -n "${PROXY_IP:-}" ]]; then
    case "$PROXY_IP" in
        *:* )
            echo "[ERROR] PROXY_IP 只写主机/IP，不要带端口：'$PROXY_IP'" >&2
            echo "        端口请用 PROXY_PORT（默认 8080）。" >&2
            exit 2
            ;;
    esac
    export PROXY_IP
    echo "[INFO] 使用显式 PROXY_IP=$PROXY_IP"
fi

if [[ -n "${PROXY_PORT:-}" ]]; then
    if [[ ! "$PROXY_PORT" =~ ^[0-9]{1,5}$ ]] \
        || (( 10#$PROXY_PORT < 1 || 10#$PROXY_PORT > 65535 )); then
        echo "[ERROR] Invalid PROXY_PORT: $PROXY_PORT" >&2
        exit 2
    fi
    export PROXY_PORT
    echo "[INFO] 使用显式 PROXY_PORT=$PROXY_PORT"
fi


# =============================================================================
# 3.2 需要透传进容器的代理配置
# =============================================================================
#
# docker run / docker exec 都不继承宿主 shell 的变量：只靠 .proxy_auth 能覆盖
# 交互路径，但 `PROXY_PASSWORD=xxx bash create_container.sh ...`（CI / 非交互）
# 到了容器里就丢了，容器只能重新解析并失败。这里把调用者显式设置过的项透传。
#
# 口令只进 docker exec（不进 docker run）：exec 的 env 不落进容器配置，
# `docker inspect` 看不到；docker run --env 会写进容器的 Env，等于落盘。
#
DOCKER_PROXY_ENV=()
for _afd_v in PROXY_IP PROXY_PORT PROXY_USER PROXY_INSECURE_SSL PROXY_CRED_FILE AFD_PROXY_IMPL AFD_PROXY_SAVE_CRED AFD_CONTAINER_NO_ENTER; do
    if [[ -n "${!_afd_v:-}" ]]; then
        DOCKER_PROXY_ENV+=(--env "${_afd_v}=${!_afd_v}")
    fi
done
DOCKER_EXEC_ENV=()
if [[ -n "${PROXY_PASSWORD:-}" ]]; then
    DOCKER_EXEC_ENV+=(--env PROXY_PASSWORD)
fi
unset _afd_v


# =============================================================================
# 4. Host 当前脚本加载 proxy
# =============================================================================

echo
echo "[INFO] Loading proxy on host..."

# shellcheck disable=SC1090
source "$PROXY_FILE" || true

if [[ -z "${ip_addr:-}" ]]; then
    echo "[ERROR] 代理不可用（地址解析失败或缺凭据），停在这里，免得写出坏配置。" >&2
    echo "        地址：bash ${USER_HOME}/shell-utils/scripts/resolve_proxy_ip.sh --verify" >&2
    echo "        凭据：交互终端里 source ${USER_HOME}/shell-utils/scripts/proxy.sh 一次（会存 .proxy_auth,600）" >&2
    echo "              或 PROXY_PASSWORD=... bash $0 ..." >&2
    echo "        确实要离线建容器：AFD_ALLOW_NO_PROXY=1 bash $0 ..." >&2
    [[ "${AFD_ALLOW_NO_PROXY:-0}" == 1 ]] || exit 1
fi

# 不再 export GIT_SSL_NO_VERIFY：TLS 由 proxy.sh 按 PROXY_INSECURE_SSL 决定，
# 那行只影响 docker CLI 子进程，既到不了宿主 git 也到不了容器，纯误导。

echo "[INFO] ip_addr=${ip_addr:-<none>} endpoint=${AFD_PROXY_ENDPOINT:-<none>}"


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

        NEEDS_POST_SETUP=1

    fi

else

    echo
    echo "[INFO] Creating container:"
    echo "       $CONTAINER_NAME"
    echo


    docker run \
        --name "$CONTAINER_NAME" \
        --env "AFD_HOME_NAME=$AFD_HOME_NAME" \
        "${DOCKER_PROXY_ENV[@]}" \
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

    NEEDS_POST_SETUP=1

fi


# 容器重建/重启后这两项都不持久（见工作区 AGENTS.md）。这里只提醒、不代做：
# 机器和镜像路径不同，写死反而更容易出错。
if [[ "${NEEDS_POST_SETUP:-0}" == 1 ]]; then
    echo
    echo "[WARN] 新容器（或刚重启）还要补两步，否则 /dev/shm 和 c++ 头文件会踩老坑：" >&2
    echo "         docker exec ${CONTAINER_NAME} mount -o remount,size=512g /dev/shm" >&2
    echo "         docker exec ${CONTAINER_NAME} ln -sfn 14.3.0 /usr/local/Ascend/ascend-toolkit/latest/include/c++/7.3.0" >&2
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
echo "[INFO] Proxy: ip_addr=${ip_addr:-<none>} endpoint=${AFD_PROXY_ENDPOINT:-<none>}"
echo "==================================================================="
echo


# 只在真有终端时才给 docker exec 加 -t：ssh 里直接跑（没有 TTY）加 -t 会报
# "the input device is not a TTY"，把建好的容器判成失败。
DOCKER_EXEC_TTY=()
if [[ "$AFD_CONTAINER_NO_ENTER" == 0 && -t 0 && -t 1 ]]; then
    DOCKER_EXEC_TTY+=(-t)
fi

# Secrets are forwarded only to this exec, by variable name, never Docker's
# persistent Config.Env or literal command arguments.
for _afd_v in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY PIP_PROXY \
    GIT_CONFIG_COUNT AFD_PROXY_GIT_CONFIG_BASE ${!GIT_CONFIG_KEY_@} ${!GIT_CONFIG_VALUE_@}; do
    if [[ -n "${!_afd_v:-}" ]]; then DOCKER_EXEC_ENV+=(--env "$_afd_v"); fi
done
unset _afd_v

exec docker exec \
    --user root \
    --env "AFD_HOME_NAME=$AFD_HOME_NAME" \
    "${DOCKER_PROXY_ENV[@]}" \
    "${DOCKER_EXEC_ENV[@]}" \
    -i "${DOCKER_EXEC_TTY[@]}" \
    "$CONTAINER_NAME" \
    bash "$SCRIPT_PATH" --inside-container
