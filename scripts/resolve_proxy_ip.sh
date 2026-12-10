#!/usr/bin/env bash
# 快速使用：解析/探测代理 HOST:PORT，适用于需要地址但不想配置 Git/pip 的调用者。
# 执行位置：代理可达的 Linux shell；以下命令从仓库根目录执行。
# 使用示例：
#   bash scripts/resolve_proxy_ip.sh --quiet
#   bash scripts/resolve_proxy_ip.sh --check 192.0.2.10:8080 --require-verify
#   bash scripts/resolve_proxy_ip.sh --no-cache --deadline 10
#   endpoint="$(bash scripts/resolve_proxy_ip.sh --quiet)" || exit 1
# 前提：Bash 的 /dev/tcp 可用；有 curl 时做 HTTP 探测。示例地址需替换。
# stdout 默认只输出 HOST:PORT，诊断走 stderr；--no-cache 禁止读写地址缓存。
# 不加载凭据、不写 Git/pip；HTTP 探测接受407，不等于带密码的实际转发已验证。
#
# resolve_proxy_ip.sh — 解析绿区 IPOP 代理的 **host:port**，供所有需要代理地址的脚本调用。
#
# v2（按评审意见修正）：
#   - 探测不再把地址拼进 bash -c，固定脚本 + 位置参数；所有来源统一校验 host/port
#   - 输出以 **完整 endpoint（HOST:PORT）** 为准，--ip-only 只给 IP，端口必须另取
#   - 显式指定的地址解析成功后也写缓存（宿主手改后容器能跟上）
#   - 缓存原子写（tmp + rename），读时严格校验
#   - --export 不再输出 PROXY_IP（避免"第二次 source 跳过解析"）
#   - 增加整体 deadline，HTTP 校验可用 --require-verify 强制
#
# 用法：
#   endpoint=$(bash resolve_proxy_ip.sh --quiet) || exit 1   # HOST:PORT，主接口
#   bash resolve_proxy_ip.sh --ip-only                       # 只取 host
#   bash resolve_proxy_ip.sh --port-only                     # 只取 port
#   exports=$(bash resolve_proxy_ip.sh --export) || exit 1
#   source /dev/stdin <<< "$exports"                       # 先检查退出码再导出
#   bash resolve_proxy_ip.sh --check 1.2.3.4:8080            # 用同一套逻辑探测指定地址
#
# 候选顺序：
#   1. 命令行参数 / PROXY_IP —— 显式指定；不可达即失败，不猜
#   2. $SSH_CLIENT 来源 IP —— 从绿区拨进来时，来源 IP 就是笔记本当前绿区 IP
#   3. 反向隧道 127.0.0.1:${AFD_TUNNEL_PORT:-18080}
#   4. 缓存 ${PROXY_CACHE:-<脚本目录>/.proxy_ip}
#
# 关于 HTTP 校验（默认开）：2xx/3xx/407 仅作为疑似 HTTP 代理的筛选信号，
# 不证明带认证的实际转发可用。没有 curl 时退化为仅 TCP 探测并告警。
# 时间预算：TCP 与 HTTP 均使用剩余 deadline（默认15s），包含少量进程启动开销。
#
# 退出码：0 成功 / 1 未找到或不可用 / 2 用法或参数错误

set -o pipefail

_pp_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || _pp_dir='.'
_pp_cache="${PROXY_CACHE:-${_pp_dir}/.proxy_ip}"
_pp_tunnel_port="${AFD_TUNNEL_PORT:-18080}"
_pp_verify_url="${AFD_PROXY_VERIFY_URL:-http://mirrors.aliyun.com/}"

_pp_port="${PROXY_PORT:-8080}"
_pp_timeout=2
_pp_http_timeout=5
_pp_deadline="${AFD_RESOLVE_DEADLINE:-15}"
_pp_verify=1
_pp_require_verify=0
_pp_quiet=0
_pp_no_cache=0
_pp_mode=endpoint          # endpoint | ip | port | export
_pp_explicit=''
_pp_check=''
_pp_unverified=0
_pp_start=$SECONDS

_pp_usage()
{
    cat >&2 <<'EOF'
用法：bash resolve_proxy_ip.sh [选项] [IP]
  --port N          目标端口（默认 $PROXY_PORT 或 8080），也是候选要探测的端口
  --timeout S       TCP 探测超时秒数（默认 2）
  --http-timeout S  HTTP 校验超时秒数（默认 5）
  --deadline S      整体时间上限秒数（默认 $AFD_RESOLVE_DEADLINE 或 15）
  --verify          做 HTTP 代理转发校验（默认开启）
  --no-verify       只做 TCP 探测（快，但可能把别的进程当成代理）
  --require-verify  没有 curl 时也要求校验通过，否则报错退出
  --ip-only         只输出 IP
  --port-only       只输出端口
  --export          输出 export ip_addr= / AFD_PROXY_PORT= / AFD_PROXY_ENDPOINT=
  --check HOST:PORT 用同一套逻辑探测指定地址，成功退出 0
  --no-cache        不读不写缓存
  --quiet           不打印诊断信息
  -h, --help        本帮助
退出码：0 成功 / 1 未找到或不可用 / 2 用法错误
EOF
}

_pp_log()
{
    [[ "$_pp_quiet" == 1 ]] || printf '[resolve] %s\n' "$*" >&2
}

_pp_warn()
{
    printf '[WARN] %s\n' "$*" >&2
}

_pp_die()
{
    local message="$1" code="${2:-1}"
    printf '[ERROR] %s\n' "$message" >&2
    exit "$code"
}

_pp_valid_port()
{
    [[ "${1:-}" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

# IPv4（每段 0~255）或合法主机名；两者都不含 shell 元字符。
# 纯数字和点的输入一律按 IPv4 严格校验（`1.2.3.4.5` 这种拼错不能被当主机名放过）。
_pp_valid_host()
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

# 拆分并校验 HOST:PORT，成功时设置 _pp_ep_host / _pp_ep_port。
_pp_split_endpoint()
{
    local raw="${1:-}" host port
    [[ "$raw" == *:* ]] || return 1
    host="${raw%:*}"
    port="${raw##*:}"
    _pp_valid_host "$host" && _pp_valid_port "$port" || return 1
    _pp_ep_host="$host"
    _pp_ep_port=$((10#$port))
    return 0
}

_pp_over_budget()
{
    (( SECONDS - _pp_start >= _pp_deadline ))
}

# TCP 探测：固定脚本 + 位置参数，地址永远不被当作 shell 代码解析。
# 单次超时会被整体预算压住，保证总耗时 ≈ deadline 而不是 deadline×候选数。
_pp_probe()
{
    local host="$1" port="$2" budget t
    _pp_valid_host "$host" && _pp_valid_port "$port" || return 1
    budget=$(( _pp_deadline - (SECONDS - _pp_start) ))
    (( budget > 0 )) || return 1
    t="$_pp_timeout"
    (( budget >= t )) || t="$budget"
    timeout "$t" bash -c 'exec 3<>/dev/tcp/"$1"/"$2"' _ "$host" "$port" 2>/dev/null
}

# 无凭据 HTTP 校验：筛选疑似代理，不保证实际转发或认证成功。
# 必须带 --noproxy ''：否则调用者的 no_proxy 会让 curl 直连，得到 000 假阴性。
_pp_http_ok()
{
    local endpoint="$1" code budget t
    if ! command -v curl >/dev/null 2>&1; then
        if (( _pp_require_verify )); then
            _pp_warn '未找到 curl，--require-verify 要求校验，判定为失败'
            return 1
        fi
        _pp_unverified=1
        _pp_warn '未找到 curl，退化为仅 TCP 探测（不保证是代理）'
        return 0
    fi
    budget=$(( _pp_deadline - (SECONDS - _pp_start) ))
    (( budget > 0 )) || return 1
    t="$_pp_http_timeout"
    (( budget >= t )) || t="$budget"
    if ! code="$(curl -s -o /dev/null --connect-timeout "$t" --max-time "$t" \
        --noproxy '' -x "http://${endpoint}" -w '%{http_code}' "$_pp_verify_url" 2>/dev/null)"; then
        _pp_log "HTTP 请求失败或超时（${endpoint}）"
        return 1
    fi
    case "$code" in
        2??|3??|407) _pp_log "HTTP 校验通过（${endpoint} → ${code}）"; return 0 ;;
        *) _pp_log "HTTP 校验失败（${endpoint} → ${code:-000}）"; return 1 ;;
    esac
}

_pp_write_cache()
{
    local endpoint="$1" dir tmp
    [[ "$_pp_no_cache" == 1 ]] && return 0
    _pp_split_endpoint "$endpoint" || return 0
    dir="$(dirname "$_pp_cache")"
    [[ -d "$dir" ]] || return 0
    tmp="$(umask 077; mktemp "${_pp_cache}.XXXXXX" 2>/dev/null)" || return 0
    printf '%s\n' "$endpoint" > "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 0; }
    mv -f "$tmp" "$_pp_cache" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    return 0
}

_pp_read_cache()
{
    local value=''
    [[ "$_pp_no_cache" == 1 ]] && return 1
    [[ -r "$_pp_cache" ]] || return 1
    value="$(head -n1 "$_pp_cache" 2>/dev/null | tr -d '\r')"
    _pp_split_endpoint "$value" || {
        _pp_warn "缓存内容非法，已忽略：${_pp_cache}"
        return 1
    }
    printf '%s' "$value"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --port)          _pp_port="${2:-}"; shift 2 || _pp_die '--port 需要参数' 2 ;;
        --timeout)       _pp_timeout="${2:-}"; shift 2 || _pp_die '--timeout 需要参数' 2 ;;
        --http-timeout)  _pp_http_timeout="${2:-}"; shift 2 || _pp_die '--http-timeout 需要参数' 2 ;;
        --deadline)      _pp_deadline="${2:-}"; shift 2 || _pp_die '--deadline 需要参数' 2 ;;
        --check)         _pp_check="${2:-}"; shift 2 || _pp_die '--check 需要参数' 2 ;;
        --verify)        _pp_verify=1; shift ;;
        --no-verify)     _pp_verify=0; shift ;;
        --require-verify) _pp_require_verify=1; shift ;;
        --ip-only)       _pp_mode=ip; shift ;;
        --port-only)     _pp_mode=port; shift ;;
        --export)        _pp_mode=export; shift ;;
        --no-cache)      _pp_no_cache=1; shift ;;
        --quiet)         _pp_quiet=1; shift ;;
        -h|--help)       _pp_usage; exit 0 ;;
        -*)              _pp_die "未知选项：$1" 2 ;;
        *)               _pp_explicit="$1"; shift ;;
    esac
done

_pp_valid_port "$_pp_port" || _pp_die "非法端口：$_pp_port" 2
_pp_port=$((10#${_pp_port}))
for _pp_num in "$_pp_timeout" "$_pp_http_timeout" "$_pp_deadline"; do
    [[ "$_pp_num" =~ ^[1-9][0-9]{0,4}$ ]] && (( _pp_num <= 86400 )) || _pp_die "非法数值（应为1～86400秒）：$_pp_num" 2
done
unset _pp_num
_pp_valid_port "$_pp_tunnel_port" || _pp_die "非法隧道端口：$_pp_tunnel_port" 2
(( ! _pp_require_verify )) || _pp_verify=1
command -v timeout >/dev/null 2>&1 || _pp_die '未找到 timeout，无法保证代理探测的时间预算。' 1

# --check：只探测，不解析。只给退出码，不打印（便于嵌到 if 里）
if [[ -n "$_pp_check" ]]; then
    _pp_split_endpoint "$_pp_check" || _pp_die "--check 需要 HOST:PORT：$_pp_check" 2
    _pp_probe "$_pp_ep_host" "$_pp_ep_port" || exit 1
    if (( _pp_verify )) && ! _pp_http_ok "${_pp_ep_host}:${_pp_ep_port}"; then
        exit 1
    fi
    exit 0
fi

_pp_explicit="${_pp_explicit:-${PROXY_IP:-}}"
_pp_endpoint=''
_pp_source=''

if [[ -n "$_pp_explicit" ]]; then
    _pp_valid_host "$_pp_explicit" \
        || _pp_die "非法 IP / 主机名：$_pp_explicit" 2
    if ! _pp_probe "$_pp_explicit" "$_pp_port"; then
        _pp_die "${_pp_explicit}:${_pp_port} 不可达（${_pp_timeout}s）。IPOP 未启动，或该 IP 不是当前绿区地址。"
    fi
    if (( _pp_verify )) && ! _pp_http_ok "${_pp_explicit}:${_pp_port}"; then
        _pp_die "${_pp_explicit}:${_pp_port} 端口可达但不是可用 HTTP 代理。"
    fi
    _pp_endpoint="${_pp_explicit}:${_pp_port}"
    _pp_source='显式指定'
    # 显式指定成功也写缓存：宿主手改 IP 后，容器能读到同一个文件。
    _pp_write_cache "$_pp_endpoint"
else
    _pp_candidates=()
    if [[ -n "${SSH_CLIENT:-}" ]]; then
        _pp_client="${SSH_CLIENT%% *}"
        if _pp_valid_host "$_pp_client"; then
            _pp_candidates+=("${_pp_client}:${_pp_port}|SSH_CLIENT(${_pp_client})")
        else
            _pp_warn "SSH_CLIENT 里的地址不合法，已忽略：${_pp_client}"
        fi
    fi
    _pp_tunnel="127.0.0.1:${_pp_tunnel_port}"
    _pp_candidates+=("${_pp_tunnel}|反向隧道 ${_pp_tunnel}")
    if _pp_cached="$(_pp_read_cache)"; then
        _pp_candidates+=("${_pp_cached}|缓存 ${_pp_cache}")
    fi

    for _pp_item in "${_pp_candidates[@]}"; do
        _pp_ep="${_pp_item%%|*}"
        _pp_why="${_pp_item#*|}"
        _pp_split_endpoint "$_pp_ep" || { _pp_log "跳过非法地址 ${_pp_ep}（${_pp_why}）"; continue; }
        if _pp_over_budget; then
            _pp_warn "已用满 ${_pp_deadline}s 预算，停止继续尝试"
            break
        fi
        if ! _pp_probe "$_pp_ep_host" "$_pp_ep_port"; then
            _pp_log "跳过 ${_pp_ep}（${_pp_why}）：端口不通"
            continue
        fi
        _pp_log "命中 ${_pp_ep}（${_pp_why}）"
        if (( _pp_verify )) && ! _pp_http_ok "$_pp_ep"; then
            _pp_log "  ${_pp_ep} 端口通但转发失败，继续下一个"
            continue
        fi
        _pp_endpoint="$_pp_ep"
        _pp_source="$_pp_why"
        # 隧道地址随 SSH 会话生灭，不当长期缓存。
        if [[ "$_pp_ep" != "$_pp_tunnel" ]]; then
            _pp_write_cache "$_pp_endpoint"
        fi
        break
    done
fi

if [[ -z "$_pp_endpoint" ]]; then
    printf '[ERROR] 未能解析出可用代理地址（端口 %s）。\n' "$_pp_port" >&2
    cat >&2 <<EOF
        排查：
          1. 笔记本 IPOP 是否启动，本机能否连通绿区；
          2. 在宿主机执行一次 bash $0（有 SSH_CLIENT 时会刷新缓存）；
          3. 显式指定：bash $0 --verify 1.2.3.4
          4. 容器内可加 SSH 反向隧道：笔记本 ssh config 加
             RemoteForward ${_pp_tunnel_port} 127.0.0.1:${_pp_port}
EOF
    exit 1
fi

_pp_split_endpoint "$_pp_endpoint" || _pp_die "内部错误：解析结果非法：$_pp_endpoint" 1
(( _pp_unverified )) && _pp_warn "结果未经 HTTP 校验，仅通过 TCP 探测：${_pp_endpoint}"

case "$_pp_mode" in
    ip)     printf '%s\n' "$_pp_ep_host" ;;
    port)   printf '%s\n' "$_pp_ep_port" ;;
    export)
        printf 'export ip_addr=%s\n' "$_pp_ep_host"
        printf 'export AFD_PROXY_PORT=%s\n' "$_pp_ep_port"
        printf 'export AFD_PROXY_ENDPOINT=%s\n' "${_pp_ep_host}:${_pp_ep_port}"
        ;;
    *)      printf '%s\n' "${_pp_ep_host}:${_pp_ep_port}" ;;
esac

_pp_log "结果：${_pp_ep_host}:${_pp_ep_port}（来源：${_pp_source}，耗时 $(( SECONDS - _pp_start ))s）"
exit 0