#!/usr/bin/env bash
# 用途：解析并配置当前 shell、Git、pip、CMake 使用的 IPOP 代理。
# 执行位置：需要代理的宿主机/容器 shell；下面从仓库根目录 source。
# 前提：Bash 4+、Git、pip3、同目录 resolve_proxy_ip.sh；代理本身已启动并可达。
# 使用示例（认证优先复用现有值/凭据，否则隐藏提示输入）：
#   source scripts/proxy.sh
# 显式指定主机和端口（示例 IP 需替换）：
#   export PROXY_IP=192.0.2.10 PROXY_PORT=8080
#   source scripts/proxy.sh
# 恢复 Git/CMake TLS 校验并禁止保存本次交互凭据：
#   export PROXY_INSECURE_SSL=0 AFD_PROXY_SAVE_CRED=0
#   source scripts/proxy.sh
# 必须 source，不能 bash 执行；不要把代理密码写进示例命令或日志。
# 会修改代理环境变量、用户 pip 和全局 Git 配置；默认可保存 scripts/.proxy_auth。
# 本环境默认关闭 Git/CMake TLS 校验；完成只代表配置写入，不等于认证转发成功。
#
# 用法：source ./proxy.sh（不要 bash proxy.sh，否则变量无法保留）。
# 代理地址自动解析：同目录 resolve_proxy_ip.sh 给 HOST:PORT；PROXY_IP/PROXY_PORT
# 显式设置时以显式值为准（PROXY_IP 只填主机/IP，端口用 PROXY_PORT）。
# 用户名默认 p_atlas；密码优先级 PROXY_PASSWORD → 现有 http(s)_proxy → ./.proxy_auth
# → 交互隐藏输入（交互输入后会写 ./.proxy_auth，600，可用 AFD_PROXY_SAVE_CRED=0 关闭）。
# TLS：IPOP 是中间人代理，默认 PROXY_INSECURE_SSL=1（关 git/cmake 校验）。
# 不启用 set -euo pipefail，避免改变调用者的 Shell 行为。

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo '请使用：source ./proxy.sh' >&2
    exit 2
fi

# 调用者即使开启了 set -x，也不在本脚本中跟踪打印凭据。
_afd_proxy_trace=0
if [[ "$-" == *x* ]]; then
    set +x
    _afd_proxy_trace=1
fi
# 失败回滚是否已做快照（未做就没什么可恢复的）。
_afd_pv_saved=0
# 快照容器：变量名 → "set:值" / "unset:"（必须是关联数组，否则字符串下标会塌成 0）。
declare -A _afd_pv=()

# 地址以 **完整 host:port** 为准（隧道场景是 127.0.0.1:18080，不是 8080），
# 由同目录 resolve_proxy_ip.sh 解析；PROXY_IP / PROXY_PORT 显式设置时以显式值为准。
# 地址先校验、后 export：失败时把 ip_addr / AFD_PROXY_ENDPOINT / AFD_PROXY_PORT
# 显式清空，调用者（create_container.sh 等）才能可靠判断"没有可用代理"。

# HOST:PORT 形状校验：主机名或 IPv4（每段 0~255），端口 1～65535。
# 纯数字和点的输入一律按 IPv4 严格校验，避免 999.9.9.999 这种拼错被当主机名放过。
_afd_proxy_valid_host()
{
    local host="${1:-}" octet
    [[ -n "$host" && ${#host} -le 253 ]] || return 1
    if [[ "$host" =~ ^[0-9.]+$ ]]; then
        [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
        for octet in "${BASH_REMATCH[@]:1}"; do
            (( 10#$octet <= 255 )) || return 1
        done
        return 0
    fi
    [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]
}

_afd_proxy_valid_endpoint()
{
    local endpoint="${1:-}" host='' port=''
    [[ "$endpoint" == *:* ]] || return 1
    host="${endpoint%:*}"
    port="${endpoint##*:}"
    _afd_proxy_valid_host "$host" || return 1
    [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$port >= 1 && 10#$port <= 65535 ))
}

_afd_proxy_resolve()
{
    local here='' raw=''
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"

    if [[ -n "${PROXY_IP:-}" ]]; then
        # PROXY_IP 只接受主机/IP：带端口会拼成 1.2.3.4:18080:8080 这种坏 URL。
        case "$PROXY_IP" in
            *:* )
                echo "[ERROR] PROXY_IP 只写主机/IP，不要带端口：'$PROXY_IP'" >&2
                echo '        端口请用 PROXY_PORT（默认 8080）。' >&2
                return 1
                ;;
        esac
        raw="${PROXY_IP}:${PROXY_PORT:-8080}"
    elif [[ -n "$here" && -f "${here}/resolve_proxy_ip.sh" ]]; then
        raw="$(bash "${here}/resolve_proxy_ip.sh" --quiet 2>/dev/null)" || raw=''
    fi

    if [[ -z "$raw" ]]; then
        echo '[ERROR] 无法解析代理地址：IPOP 未启动，或本机不在绿区。' >&2
        echo "        排查：bash ${here:-.}/resolve_proxy_ip.sh --verify" >&2
        echo '        或显式指定：export PROXY_IP=<当前绿区IP>; source ./proxy.sh' >&2
        return 1
    fi
    if ! _afd_proxy_valid_endpoint "$raw"; then
        echo "[ERROR] 代理地址格式不合法：'$raw'（期望 HOST:PORT）" >&2
        return 1
    fi

    export AFD_PROXY_ENDPOINT="$raw"
    export AFD_PROXY_PORT="${raw##*:}"
    export ip_addr="${raw%:*}"
    return 0
}

_afd_proxy_encode()
{
    local LC_ALL=C value="$1" result='' char hex index
    for ((index=0; index<${#value}; index++)); do
        char="${value:index:1}"
        case "$char" in
            [a-zA-Z0-9.~_-]) result+="$char" ;;
            *) printf -v hex '%%%02X' "'$char"; result+="$hex" ;;
        esac
    done
    printf '%s' "$result"
}

# 失败回滚：把调用者原来的代理状态记下来（变量 + git/pip 键），失败时原样恢复。
# ip_addr / AFD_PROXY_* 不在此列：它们是本脚本的"解析结果"，失败就该是空的。
_afd_proxy_snapshot()
{
    local name
    _afd_pv=()
    for name in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY \
                PIP_PROXY PIP_INDEX_URL PIP_TRUSTED_HOST GIT_SSL_NO_VERIFY CMAKE_TLS_VERIFY \
                GIT_CONFIG_COUNT AFD_PROXY_GIT_CONFIG_BASE ${!GIT_CONFIG_KEY_@} ${!GIT_CONFIG_VALUE_@}; do
        if [[ -n "${!name+x}" ]]; then
            _afd_pv["$name"]="set:${!name}"
        else
            _afd_pv["$name"]='unset:'
        fi
    done
    _afd_pv_git_http_proxy="$(git config --global --get http.proxy 2>/dev/null || true)"
    _afd_pv_git_https_proxy="$(git config --global --get https.proxy 2>/dev/null || true)"
    _afd_pv_git_ssl_verify="$(git config --global --get http.sslVerify 2>/dev/null || true)"
    _afd_pv_pip_index="$(pip3 config --user get global.index-url 2>/dev/null || true)"
    _afd_pv_pip_trusted="$(pip3 config --user get global.trusted-host 2>/dev/null || true)"
    _afd_pv_saved=1
}

_afd_restore_git_key()
{
    if [[ -n "${2:-}" ]]; then
        git config --global --replace-all "$1" "$2" 2>/dev/null || true
    else
        git config --global --unset-all "$1" 2>/dev/null || true
    fi
}

_afd_restore_pip_key()
{
    if [[ -n "${2:-}" ]]; then
        pip3 config --user set "$1" "$2" >/dev/null 2>&1 || true
    else
        pip3 config --user unset "$1" >/dev/null 2>&1 || true
    fi
}

_afd_proxy_restore()
{
    local name pair
    (( _afd_pv_saved )) || return 0
    for name in ${!GIT_CONFIG_KEY_@} ${!GIT_CONFIG_VALUE_@}; do unset "$name"; done
    for name in "${!_afd_pv[@]}"; do
        pair="${_afd_pv[$name]}"
        case "$pair" in
            set:*)   printf -v "$name" '%s' "${pair#set:}"; export "$name" ;;
            unset:*) unset "$name" ;;
        esac
    done
    _afd_restore_git_key http.proxy "$_afd_pv_git_http_proxy"
    _afd_restore_git_key https.proxy "$_afd_pv_git_https_proxy"
    _afd_restore_git_key http.sslVerify "$_afd_pv_git_ssl_verify"
    _afd_restore_pip_key global.index-url "$_afd_pv_pip_index"
    _afd_restore_pip_key global.trusted-host "$_afd_pv_pip_trusted"
}

_afd_proxy_setup()
{
    local port="${AFD_PROXY_PORT:-}" user="${PROXY_USER:-p_atlas}"
    local password='' auth='' from_prompt=0 here='' cred='' _afd_cred_tmp=''
    local existing="${http_proxy:-${HTTP_PROXY:-${https_proxy:-${HTTPS_PROXY:-}}}}"
    local insecure="${PROXY_INSECURE_SSL:-1}" encoded_user tool

    # 地址由 _afd_proxy_resolve 负责；这里只做兜底判断，避免写出
    # http://user:pass@:8080 这种坏 URL，也避免把工具缺失误报成地址问题。
    [[ -n "${ip_addr:-}" && -n "$port" ]] || {
        echo '[ERROR] 没有可用的代理地址，已跳过 git/pip 配置。' >&2
        return 1
    }
    for tool in git pip3; do
        command -v "$tool" >/dev/null 2>&1 || {
            echo "[ERROR] 未找到 $tool，请先安装。" >&2
            return 1
        }
    done

    if [[ ! "$port" =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
        echo '[ERROR] 代理端口必须是 1～65535。' >&2
        return 1
    fi
    [[ "$insecure" == 0 || "$insecure" == 1 ]] || {
        echo '[ERROR] PROXY_INSECURE_SSL 只能是 0 或 1。' >&2
        return 1
    }
    [[ "${AFD_PROXY_SAVE_CRED:-1}" == 0 || "${AFD_PROXY_SAVE_CRED:-1}" == 1 ]] || {
        echo '[ERROR] AFD_PROXY_SAVE_CRED 只能是 0 或 1。' >&2
        return 1
    }
    port=$((10#$port))
    encoded_user="$(_afd_proxy_encode "$user")" || return 1
    # 从这里开始会改调用者的环境/配置，先记快照，失败时原样恢复。
    _afd_proxy_snapshot

    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
    cred="${PROXY_CRED_FILE:-${here}/.proxy_auth}"

    # 只复用含 username:password 的 HTTP 代理；不接受缺少冒号的旧错误格式。
    if [[ -z "${PROXY_PASSWORD+x}" && "$existing" == http://*:*@* ]]; then
        auth="${existing#http://}"
        auth="${auth%@*}"
        if [[ "${auth%%:*}" != "$encoded_user" || "$auth" == *@* || -z "${auth#*:}" ]]; then
            auth=''
        fi
    fi
    # 已保存的凭据（600），避免每个新容器都要输一次密码；PROXY_PASSWORD 显式设置时以它为准。
    if [[ -z "$auth" && -z "${PROXY_PASSWORD+x}" && -r "$cred" ]]; then
        auth="$(head -n1 "$cred" 2>/dev/null | tr -d '[:space:]')"
        if [[ "${auth%%:*}" != "$encoded_user" || -z "${auth#*:}" ]]; then
            auth=''
        fi
    fi

    if [[ -z "$auth" ]]; then
        if [[ -n "${PROXY_PASSWORD+x}" ]]; then
            password="$PROXY_PASSWORD"
        elif [[ -t 0 ]]; then
            read -r -s -p "请输入代理密码（用户 $user）: " password || return 1
            printf '\n'
            from_prompt=1
        else
            echo '[ERROR] 非交互环境请先设置 PROXY_PASSWORD，或在交互终端首次 source。' >&2
            return 1
        fi
        [[ -n "$password" ]] || { echo '[ERROR] 代理密码不能为空。' >&2; return 1; }
        auth="${encoded_user}:$(_afd_proxy_encode "$password")" || return 1
        # 只持久化"交互输入"的密码：环境变量传进来的按调用者意图不落盘。
        # 先建 600 的临时文件再改名：不能"先写目标文件再 chmod"，umask 期间别人可读。
        if (( from_prompt )) && [[ "${AFD_PROXY_SAVE_CRED:-1}" == 1 ]]; then
            _afd_cred_tmp="${cred}.tmp.$$"
            if ( umask 077; printf '%s\n' "$auth" > "$_afd_cred_tmp" ) 2>/dev/null \
                && chmod 600 "$_afd_cred_tmp" 2>/dev/null \
                && mv -f "$_afd_cred_tmp" "$cred" 2>/dev/null; then
                echo "[INFO] 凭据已保存：$cred（600；AFD_PROXY_SAVE_CRED=0 可关闭）" >&2
            else
                rm -f "$_afd_cred_tmp" 2>/dev/null
                echo "[WARN] 凭据保存失败（本次会话仍可用，但不会落盘）：$cred" >&2
            fi
            unset _afd_cred_tmp
        fi
    fi

    # Shell 代理：保留 ip_addr 命名，兼容既有脚本；认证信息正确做 URL 编码。
    export http_proxy="http://${auth}@${ip_addr}:${port}"
    export https_proxy="$http_proxy"
    export no_proxy="${PROXY_NO_PROXY:-127.0.0.1,localhost,local,.local}"
    export HTTP_PROXY="$http_proxy" HTTPS_PROXY="$https_proxy" NO_PROXY="$no_proxy"
    # 不动调用者自己的 PROXY_PASSWORD：需要清理请自行 unset（这里删掉会让 CI 的
    # 第二个子 shell 又得重设一遍）。

    # pip 下载源：沿用现有 HTTP 阿里云镜像，不把代理密码另存到 pip 配置。
    # HTTP/trusted-host 降低传输安全性；可验证证书时应改为 HTTPS 镜像。
    pip3 config --user set global.index-url 'http://mirrors.aliyun.com/pypi/simple/' || return 1
    pip3 config --user set global.trusted-host 'mirrors.aliyun.com' || return 1
    export PIP_INDEX_URL='http://mirrors.aliyun.com/pypi/simple/'
    export PIP_TRUSTED_HOST='mirrors.aliyun.com'
    export PIP_PROXY="$http_proxy"

    # 仅修复全局作用域的重复项；不擅自修改系统级、仓库级或 include 文件。
    # Runtime Git config overrides inherited file config without persisting auth.
    local git_count="${GIT_CONFIG_COUNT:-0}" git_base key_var value_var key
    [[ "$git_count" =~ ^[0-9]{1,4}$ ]] && (( 10#$git_count <= 4096 )) || return 1
    git_count=$((10#$git_count))
    git_base="${AFD_PROXY_GIT_CONFIG_BASE:-$git_count}"
    [[ "$git_base" =~ ^[0-9]{1,4}$ ]] || return 1
    git_base=$((10#$git_base))
    key_var="GIT_CONFIG_KEY_${git_base}"
    if (( git_base + 2 > git_count )) || [[ "${!key_var:-}" != http.proxy ]]; then
        git_base="$git_count"
        git_count=$((git_count + 2))
    fi
    for key in http.proxy https.proxy; do
        key_var="GIT_CONFIG_KEY_${git_base}"
        value_var="GIT_CONFIG_VALUE_${git_base}"
        printf -v "$key_var" '%s' "$key"
        printf -v "$value_var" '%s' "$http_proxy"
        export "$key_var" "$value_var"
        git_base=$((git_base + 1))
    done
    export AFD_PROXY_GIT_CONFIG_BASE="$((git_base - 2))" GIT_CONFIG_COUNT="$git_count"
    if [[ "${AFD_PROXY_SAVE_CRED:-1}" == 1 ]]; then
        git config --global --replace-all http.proxy "$http_proxy" || return 1
        git config --global --replace-all https.proxy "$https_proxy" || return 1
    fi

    # IPOP 是中间人代理：默认关闭校验（PROXY_INSECURE_SSL=1）。
    # cmake 的 libcurl 不吃 GIT_SSL_NO_VERIFY，必须单独给 CMAKE_TLS_VERIFY，
    # 否则 csrc/build_aclnn.sh 拉第三方包会 error 60。
    if [[ "$insecure" == 1 ]]; then
        git config --global --replace-all http.sslVerify false || return 1
        export GIT_SSL_NO_VERIFY=1
        export CMAKE_TLS_VERIFY=0
        echo '[WARN] 已关闭 Git/cmake TLS 证书验证（IPOP 中间人代理），仅限本环境使用。'
    else
        git config --global --replace-all http.sslVerify true || return 1
        unset GIT_SSL_NO_VERIFY
        export CMAKE_TLS_VERIFY=1
    fi

    echo '========== Proxy Setup Complete =========='
    echo "Proxy: ${ip_addr}:${port}（认证信息不打印）"
    echo "pip index: $PIP_INDEX_URL"
    echo "Git TLS verify: $([[ "$insecure" == 1 ]] && echo false || echo true)（CMAKE_TLS_VERIFY=$CMAKE_TLS_VERIFY）"
    echo '[INFO] 配置已写入，不代表代理链路可用；请先检查宿主机 IPOP。'
    echo '[WARN] 代理环境含认证信息，请勿分享完整环境或调试日志。AFD_PROXY_SAVE_CRED=0 时新认证仅用于本次进程环境。'
}

_afd_proxy_rc=1
if _afd_proxy_resolve && _afd_proxy_setup; then
    _afd_proxy_rc=0
else
    # 失败就把本次解析结果清掉：别让调用者拿着半截地址继续写 git/pip 配置。
    export ip_addr='' AFD_PROXY_ENDPOINT='' AFD_PROXY_PORT=''
    # 并把已经改过的环境变量 / git / pip 键恢复成进入本脚本前的样子。
    _afd_proxy_restore
fi

unset -f _afd_proxy_setup _afd_proxy_encode _afd_proxy_resolve \
    _afd_proxy_valid_endpoint _afd_proxy_valid_host \
    _afd_proxy_snapshot _afd_proxy_restore _afd_restore_git_key _afd_restore_pip_key
unset _afd_pv _afd_pv_saved _afd_pv_git_http_proxy _afd_pv_git_https_proxy \
    _afd_pv_git_ssl_verify _afd_pv_pip_index _afd_pv_pip_trusted 2>/dev/null
if [[ "${_afd_proxy_trace:-0}" == 1 ]]; then
    unset _afd_proxy_trace
    set -x
else
    unset _afd_proxy_trace
fi

if [[ "$_afd_proxy_rc" == 1 ]]; then
    unset _afd_proxy_rc
    return 1
fi
unset _afd_proxy_rc

# ==========================================
# Troubleshooting（先基础设施，再软件配置）
# ==========================================
# 如果代理配置完成后仍然无法联网：
# 1. 检查宿主机上的 IPOP 是否正常启动。
# 2. 确认 IPOP 的代理映射正常，监听地址和端口可用。
# 3. 检查当前环境能否连接代理（IP 由 resolve_proxy_ip.sh 解析）：
#      bash resolve_proxy_ip.sh --verify
# 4. 检查 Shell、Git、pip 的代理/源配置，以及其他作用域和环境变量的覆盖。
# 5. 如果只有 Git 失败，再排查 TLS 证书、动态库及 Git 配置来源。
#
# 检查代理链路（有超时，不自动执行；-v 可能暴露认证信息，不要直接分享输出）：
#   curl -v --connect-timeout 5 --max-time 20 --noproxy '' \
#     --proxy "${http_proxy}" https://github.com/
#
# 检查 Git 配置来源（结果含代理认证信息，发给别人前先脱敏）：
#   git config --show-origin --show-scope --get-all http.proxy
#   git config --show-origin --show-scope --get-all https.proxy
#   git config --show-origin --show-scope --get-urlmatch http.proxy https://github.com/
#   git config --show-origin --show-scope --get-urlmatch http.sslVerify https://github.com/
#   pip3 config debug
#
# 换 IP：export PROXY_IP=新IP，然后 source ./proxy.sh；密码从 ./.proxy_auth 或当前终端复用。
# 恢复 TLS 验证（默认关闭）：export PROXY_INSECURE_SSL=0; source ./proxy.sh
# 关掉凭据落盘：export AFD_PROXY_SAVE_CRED=0; source ./proxy.sh
#
# 注意：IPOP 未启动或代理映射失效时，修改 Git/pip 配置通常无法解决问题。
# TLS 证书错误与 EVP_md2/OPENSSL_x.y.z 动态库冲突不是同一类问题；
# 关闭证书验证无法修复动态库版本冲突。
