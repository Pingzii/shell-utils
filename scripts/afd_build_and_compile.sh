#!/usr/bin/env bash
# 用途：在 Ascend 容器内构建 vLLM、vLLM-Ascend 和 afd-plugin。
# 执行位置：容器内，当前目录为 shell-utils 仓库根目录。
# 前提：可用的 CANN、torch/torch_npu、NPU 和网络/代理；保留同目录辅助脚本。
# 使用示例：
#   AFD_HOME_NAME=my_afd bash scripts/afd_build_and_compile.sh --preflight-only
#   AFD_HOME_NAME=my_afd bash scripts/afd_build_and_compile.sh --force
#   AFD_HOME_NAME=my_afd bash scripts/afd_build_and_compile.sh
#   AFD_ROOT=/home/my_afd/AFD bash scripts/afd_build_and_compile.sh --preflight-only
# 参数：--preflight-only 只扫描/必要时修复 SSL；--force 强制重新 clone 和构建。
# 首次/新容器完整构建用 --force；它会删除对应源码目录，先保存本地修改。
# 重复构建仅在确认当前容器已安装成功后省略 --force，沿用 HEAD/SOC stamp。
# 输出：AFD 根目录下 logs/afd_build_all.log、logs/afd_preflight.json、.build_stamps/。
# 会改变当前 Python 环境；不负责建容器或加载代理。更多说明见 README.md。
# Triton 3.6.0+dev20261215：精确版本已安装则复用，否则提供可信 wheel URL/大小进行续传校验。
# 可用 AFD_WHEEL_CACHE 指定持久缓存；中断后原命令重跑即可，无须 --force。
# 缺少该版本时设置 TRITON_ASCEND_WHEEL_URL/SIZE；不猜测 dev wheel 的地址、ABI 或字节数。
#
#
# =============================================================================
# afd_build_and_compile.sh
#
# A5 / Ascend950 AFD 推理栈一键构建脚本
#
# 工作目录为 /home/<目录名>/AFD，运行时输入目录名，回车默认 s00988495。
# 可通过 AFD_HOME_NAME 预设目录名；从 create_container.sh 初始化的 shell 中
# 自动沿用其选择。显式设置 AFD_ROOT 时，优先使用该完整路径，不再提问。
#
# !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
# !!! 重要：首次使用必须添加 --force 参数                              !!!
# !!!                                                                        !!!
# !!!   bash afd_build_and_compile.sh --force                                !!!
# !!!                                                                        !!!
# !!! 新容器可能复用 /home 下旧的源码和 build stamp，但容器内 Python 包    !!!
# !!! 仍来自基础镜像。不加 --force 可能错误跳过 vLLM / vLLM-Ascend 安装。   !!!
# !!! 只有确认当前容器已经完整构建成功后，后续执行才可以不加 --force。       !!!
# !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
#
# 前提：
#   1. 已经进入 Docker 容器
#   2. proxy 已经在进入容器时自动 source
#   3. pip / git proxy 已经配置完成
#   4. 基础镜像已经包含可用的 torch / torch_npu
#   5. detect_soc.sh、afd_preflight.sh、afd_ssl_fix.sh 与本脚本位于同一目录。
#      构建前先扫描 SSL / HTTPS；动态库冲突自动准备隔离环境，复查通过才继续。
#      始终探测并导出实际 SOC，覆盖镜像或调用环境值；探测失败则停止。
#      只扫描可用 --preflight-only；离线缓存环境可设 AFD_PREFLIGHT_NET=0 跳过网络探测。
#
#
# 仓库策略：
#
#   vLLM
#     repo:
#       https://github.com/vllm-project/vllm.git
#
#     ref:
#       v0.36.0 (commit 770a0d5e)
#
#     特殊处理：
#       只获取 v0.36.0
#       depth = 1
#
#
#   vLLM-Ascend
#     repo:
#       https://github.com/vllm-project/vllm-ascend.git
#
#     commit:
#       86f638ed
#
#     处理：
#       正常 git clone 整个仓库
#       checkout 86f638ed
#
#
#   afd-plugin
#     repo:
#       https://github.com/vllm-project/afd-plugin.git
#
#     branch:
#       main
#
#     处理：
#       正常 git clone 整个仓库
#       checkout main
#       通过 vllm.general_plugins entry point 安装 AFD
#       不修改 vLLM / vLLM-Ascend 源码树
#
#
# 编译顺序：
#
#   clone / checkout
#        ↓
#   vLLM empty
#        ↓
#   vLLM-Ascend
#        ↓
#   afd-plugin
#        ↓
#   完整验证
#
#
# 首次执行（必须）：
#
#   bash afd_build_and_compile.sh --force
#
#
# 后续执行（确认当前容器已经完整构建成功）：
#
#   bash afd_build_and_compile.sh
#
#
# 本脚本不会：
#
#   - source proxy.sh
#   - 创建 Docker
#   - 修改 Docker 配置
#   - 应用 patch
#
# =============================================================================

set -euo pipefail

# 启动时先展示目录选择方式。
printf '%s\n' \
    '[目录选择] /home 下的工作目录名可以自定义：' \
    '  直接回车：使用默认目录名 s00988495。' \
    '  输入名称：例如 s00988495_xxxx，使用 /home/s00988495_xxxx。' \
    '  预设名称：AFD_HOME_NAME=s00988495_xxxx bash afd_build_and_compile.sh ...'
printf '%s\n' '  AFD 构建目录为 /home/<目录名>/AFD；显式设置 AFD_ROOT 时优先使用该路径。'
if [[ -n "${AFD_ROOT:-}" ]]; then
    printf '  当前 AFD_ROOT：%s，不再提问目录名。\n' "$AFD_ROOT"
elif [[ -n "${AFD_HOME_NAME:-}" ]]; then
    printf '  当前已预设目录名：%s，将沿用该选择。\n' "$AFD_HOME_NAME"
fi



# =============================================================================
# 0. 参数
# =============================================================================

FORCE=0
PREFLIGHT_ONLY=0

for arg in "$@"; do
    case "$arg" in
        --force|-f)
            FORCE=1
            ;;

        --preflight-only)
            PREFLIGHT_ONLY=1
            ;;

        *)
            echo "[ERROR] Unknown argument: $arg"
            echo
            echo "Usage:"
            echo "  bash $0"
            echo "  bash $0 --force"
            echo "  bash $0 --preflight-only"
            exit 2
            ;;
    esac
done


# =============================================================================
# 1. 全局配置
# =============================================================================

# -----------------------------------------------------------------------------
# AFD 根目录
#
# 最终目录结构：
#
# /home/<目录名>/AFD/
#
# ├── vllm/
# ├── vllm-ascend/
# ├── afd-plugin/
#
# ├── logs/
# │   └── afd_build_all.log
#
# └── .build_stamps/
#     ├── vllm
#     ├── vllm-ascend
#     └── afd-plugin
#
# -----------------------------------------------------------------------------

if [[ -n "${AFD_ROOT:-}" ]]; then
    ROOT="$AFD_ROOT"
else
    if [[ -z "${AFD_HOME_NAME:-}" ]]; then
        IFS= read -r -p "请输入 /home 下的目录名 [s00988495]: " AFD_HOME_NAME || true
        AFD_HOME_NAME="${AFD_HOME_NAME:-s00988495}"
    fi

    if [[ ! "$AFD_HOME_NAME" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
        echo "[ERROR] 目录名必须以字母、数字或下划线开头，且只能包含字母、数字、下划线、点和连字符。" >&2
        exit 2
    fi

    export AFD_HOME_NAME
    ROOT="/home/${AFD_HOME_NAME}/AFD"
fi


# -----------------------------------------------------------------------------
# LOG
#
# 用于记录：
#
#   “整个构建过程中发生了什么”
#
# 包括：
#
#   git clone
#   git fetch
#   git checkout
#   pip install
#   编译输出
#   Python import
#   ERROR
#
# 所有输出：
#
#   1. 正常显示在终端
#   2. 同时写入：
#
#      /home/<目录名>/AFD/logs/afd_build_all.log
#
# -----------------------------------------------------------------------------

LOG_DIR="${ROOT}/logs"

LOG="${LOG_DIR}/afd_build_all.log"


# -----------------------------------------------------------------------------
# Build Stamp
#
# .build_stamps 不是 Git 自带功能，
# 是这个脚本自己维护的“成功编译记录”。
#
# 例如：
#
#   .build_stamps/vllm-ascend
#
# 里面保存：
#
#   上一次成功 build 时对应仓库的 Git HEAD 和探测到的 SOC_VERSION
#
#
# 下一次执行：
#
#   当前 HEAD、SOC_VERSION 均与 stamp 一致
#
#       ↓
#
#   说明该源码版本已经成功 build
#
#       ↓
#
#   跳过 build
#
#
# 如果：
#
#   当前 HEAD 或 SOC_VERSION 与 stamp 不一致（旧 stamp 未记录 SOC 也重编）
#
#       ↓
#
#   源码发生变化
#
#       ↓
#
#   重新 build
#
#
# 所以：
#
#   LOG
#     = 构建过程记录
#
#   STAMP_DIR
#     = 已成功编译版本记录
#
# -----------------------------------------------------------------------------

STAMP_DIR="${ROOT}/.build_stamps"


# =============================================================================
# 2. 仓库版本
# =============================================================================

# -----------------------------------------------------------------------------
# vLLM
#
# 只获取 v0.36.0，depth=1，并校验目标 commit。
# -----------------------------------------------------------------------------

VLLM_URL="https://github.com/vllm-project/vllm.git"

VLLM_REF="v0.36.0"

VLLM_COMMIT="770a0d5eab903ce8c34f7fd24334cb190dabae94"


# -----------------------------------------------------------------------------
# vLLM-Ascend
#
# 正常完整 clone，然后 checkout 固定 commit。
# -----------------------------------------------------------------------------

VLLM_ASCEND_URL="https://github.com/vllm-project/vllm-ascend.git"

VLLM_ASCEND_COMMIT="86f638ed289d480cac305f2a94b1fdbfbe74f3b5"


# -----------------------------------------------------------------------------
# afd-plugin
#
# 正常完整 clone，使用 main。
# -----------------------------------------------------------------------------

AFD_PLUGIN_URL="https://github.com/vllm-project/afd-plugin.git"

AFD_PLUGIN_BRANCH="main"


# =============================================================================
# 3. 创建目录
# =============================================================================

mkdir -p \
    "$ROOT" \
    "$LOG_DIR" \
    "$STAMP_DIR"


# =============================================================================
# 4. 日志
#
# tee -a：
#
#   输出显示到终端
#       +
#   追加写入日志
#
# 2>&1：
#
#   stderr 合并到 stdout
#
# =============================================================================

exec > >(tee -a "$LOG") 2>&1

# 构建进程及其子进程统一关闭 Git / CMake 下载的 TLS 证书校验。
export CMAKE_TLS_VERIFY=0
export GIT_SSL_NO_VERIFY=1
echo "[env] Git / CMake TLS certificate verification disabled"


step()
{
    echo
    echo "==================================================================="
    echo ">>> $1"
    echo "==================================================================="
    echo
}


# =============================================================================
# 5. 基础环境检查
# =============================================================================

step "0/5 检查基础环境"


if [[ "$PREFLIGHT_ONLY" -eq 0 ]]; then
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
    echo "!!! 重要：首次使用必须运行："
    echo "!!!"
    echo "!!!   bash $0 --force"
    echo "!!!"
    echo "!!! 不带 --force 只适用于当前容器已经完整构建成功后的重复执行。"
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
    echo

    if [[ "$FORCE" -eq 1 ]]; then
        echo "[INFO] --force 已启用：将从零 clone 并重新 build。"
    else
        echo "[WARN] 当前未使用 --force。"
        echo "[WARN] 如果这是首次使用，请立即停止并改用："
        echo "[WARN] bash $0 --force"
    fi
fi


if ! command -v git >/dev/null 2>&1; then
    echo "[ERROR] git not found."
    exit 1
fi


if ! command -v python3 >/dev/null 2>&1; then
    echo "[ERROR] python3 not found."
    exit 1
fi


# 在任何 clone / --force 删除源码 / pip install 之前执行，继承实际构建环境。
BUILD_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$BUILD_SCRIPT_DIR/afd_preflight.sh" ]]; then
    echo "[ERROR] afd_preflight.sh must be next to afd_build_and_compile.sh." >&2
    exit 1
fi
PREFLIGHT_ARGS=(--python "$(command -v python3)" --json "$LOG_DIR/afd_preflight.json")
case "${AFD_PREFLIGHT_NET:-1}" in
    1) ;;
    0) PREFLIGHT_ARGS+=(--no-net) ;;
    *) echo "[ERROR] AFD_PREFLIGHT_NET must be 0 or 1." >&2; exit 2 ;;
esac
if ! bash "$BUILD_SCRIPT_DIR/afd_preflight.sh" "${PREFLIGHT_ARGS[@]}"; then
    # 只对报告中识别出的 OpenSSL 动态库错误尝试修复；网络错误不会触发换库。
    SSL_STATE_DIR="${AFD_SSL_STATE_DIR:-$ROOT/.ssl-repair}"
    if [[ ! -f "$BUILD_SCRIPT_DIR/afd_ssl_fix.sh" ]]; then
        echo "[ERROR] afd_ssl_fix.sh must be next to afd_build_and_compile.sh." >&2
        echo "[ERROR] SSL preflight failed; no source cleanup, clone or compilation was started." >&2
        exit 1
    fi
    if ! PYTHON="$(command -v python3)" bash "$BUILD_SCRIPT_DIR/afd_ssl_fix.sh" apply \
        --state-dir "$SSL_STATE_DIR" --report "$LOG_DIR/afd_preflight.json"; then
        echo "[ERROR] SSL repair failed; no source cleanup, clone or compilation was started." >&2
        exit 1
    fi
    if [[ ! -f "$SSL_STATE_DIR/env.sh" ]]; then
        echo "[ERROR] SSL repair did not produce env.sh; compilation must not continue." >&2
        exit 1
    fi
    source "$SSL_STATE_DIR/env.sh"
    PREFLIGHT_ARGS[1]="$(command -v python3)"
    echo "[INFO] SSL 环境已加载，重新执行完整 preflight。"
    if ! bash "$BUILD_SCRIPT_DIR/afd_preflight.sh" "${PREFLIGHT_ARGS[@]}"; then
        echo "[ERROR] SSL repair validation failed; no source cleanup, clone or compilation was started." >&2
        exit 1
    fi
fi
if [[ "$PREFLIGHT_ONLY" -eq 1 ]]; then
    echo "[DONE] Preflight only. Report: $LOG_DIR/afd_preflight.json"
    exit 0
fi


echo "[env] Python:"
python3 --version


echo
echo "[env] pip:"
python3 -m pip --version


echo
echo "[env] git:"
git --version


echo
echo "[env] pip index:"
python3 -m pip config get \
    global.index-url \
    2>/dev/null || true


echo
echo "[env] git http.proxy:"
git config --global \
    --get http.proxy \
    2>/dev/null | sed -E 's#(https?://)[^@/]*@#\1***@#g' || true


# =============================================================================
# 6. torch / torch_npu 检查
# =============================================================================

echo
echo "[env] Checking torch / torch_npu..."


python3 - <<'PY'
from importlib.metadata import version
import torch
import torch_npu

print("torch     =", torch.__version__)
print("torch_npu =", torch_npu.__version__)

# Match the pinned Ascend requirements before clone/cleanup or package installation.
for package, expected in (
    ("torch", "2.13.0+cpu"),
    ("torch-npu", "2.13.0.post1+dev20261216"),
):
    actual = version(package)
    if actual != expected:
        raise RuntimeError(
            f"vLLM 0.36 / Ascend 86f638ed requires {package}=={expected}; "
            f"found {actual}. Select a matching container; this script does not upgrade torch."
        )

if not hasattr(torch, "npu"):
    raise RuntimeError("torch.npu is unavailable")

count = torch.npu.device_count()

print("NPU count =", count)

if count <= 0:
    raise RuntimeError("No NPU detected")

print("NPU 0     =", torch.npu.get_device_name(0))
PY


# =============================================================================
# 7. SOC_VERSION 探测
#
# 例如：
#
#   Ascend950PR_957d
#
# 转换为：
#
#   ascend950pr_957d
#
# =============================================================================

SOC_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$SOC_SCRIPT_DIR/detect_soc.sh" ]]; then
    echo "[ERROR] detect_soc.sh must be next to afd_build_and_compile.sh." >&2
    exit 1
fi

# source 在本构建进程中导出 SOC_VERSION，后续 git/pip/编译子进程继承探测值。
# 不放在命令替换的子 shell 中，也不使用镜像 ENV 作为默认值。
source "$SOC_SCRIPT_DIR/detect_soc.sh"


echo
echo "[env] SOC_VERSION=$SOC_VERSION (detected and exported)"


# =============================================================================
# 8. Clone vLLM
#
# vLLM 仓库较大，所以特殊处理：
#
#   只获取：
#
#       v0.36.0
#
#   depth：
#
#       1
#
#
# 实际命令：
#
#   git clone
#       --branch v0.36.0
#       --single-branch
#       --depth 1
#
#
# 注意：
#
# v0.36.0 是 tag，
# 但 git clone --branch 同样支持指定 tag。
#
# =============================================================================

clone_vllm()
{
    local dir="$ROOT/vllm"


    echo
    echo "-------------------------------------------------------------------"
    echo "[repo] vllm"
    echo "[repo] URL   : $VLLM_URL"
    echo "[repo] ref   : $VLLM_REF"
    echo "[repo] depth : 1"
    echo "-------------------------------------------------------------------"


    # -------------------------------------------------------------------------
    # --force
    # -------------------------------------------------------------------------

    if [[ "$FORCE" -eq 1 && -d "$dir" ]]; then

        echo "[clone] --force: removing old vllm"
        echo "        $dir"

        rm -rf "$dir"

    fi


    # -------------------------------------------------------------------------
    # 第一次 clone
    # -------------------------------------------------------------------------

    if [[ ! -d "$dir/.git" ]]; then

        echo
        echo "[clone] vLLM uses shallow clone."
        echo "[clone] Only downloading:"
        echo "        ref   = $VLLM_REF"
        echo "        depth = 1"
        echo
        echo "[clone] Full vLLM Git history will NOT be downloaded."
        echo


        git clone \
            --branch "$VLLM_REF" \
            --single-branch \
            --depth 1 \
            "$VLLM_URL" \
            "$dir"


    else

        echo
        echo "[clone] vLLM already exists."
        echo "[clone] Skip clone."


        # 如果之前已有仓库但 tag 不存在，
        # 只 fetch 需要的 tag。
        if ! git -C "$dir" \
            rev-parse \
            "$VLLM_REF^{commit}" \
            >/dev/null 2>&1; then

            echo
            echo "[git] $VLLM_REF not found locally."
            echo "[git] Fetching only specified ref with depth=1."


            git -C "$dir" fetch \
                --depth 1 \
                origin \
                "refs/tags/$VLLM_REF:refs/tags/$VLLM_REF"

        fi

    fi


    # -------------------------------------------------------------------------
    # 固定版本构建：
    #
    # detached HEAD 到指定 tag。
    # -------------------------------------------------------------------------

    git -C "$dir" checkout \
        --detach \
        "$VLLM_REF"


    local actual_head

    actual_head="$(git -C "$dir" rev-parse HEAD)"

    if [[ "$actual_head" != "$VLLM_COMMIT" ]]; then
        echo "[ERROR] vLLM HEAD mismatch."
        echo "        expected: $VLLM_COMMIT"
        echo "        actual  : $actual_head"
        exit 1
    fi


    echo
    echo "[git] vLLM HEAD:"

    git -C "$dir" log \
        --oneline \
        -1


    echo
    echo "[git] shallow repository:"

    git -C "$dir" rev-parse \
        --is-shallow-repository


    echo
}


# =============================================================================
# 9. Clone vLLM-Ascend
#
# vLLM-Ascend：
#
#   正常 git clone
#
# 不使用：
#
#   --depth
#   --single-branch
#
#
# 即下载正常完整 Git 仓库。
#
# clone 完以后：
#
#   checkout --detach 86f638ed
#
# =============================================================================

clone_vllm_ascend()
{
    local dir="$ROOT/vllm-ascend"


    echo
    echo "-------------------------------------------------------------------"
    echo "[repo] vllm-ascend"
    echo "[repo] URL    : $VLLM_ASCEND_URL"
    echo "[repo] commit : $VLLM_ASCEND_COMMIT"
    echo "[repo] clone  : normal full git clone"
    echo "-------------------------------------------------------------------"


    # -------------------------------------------------------------------------
    # --force
    # -------------------------------------------------------------------------

    if [[ "$FORCE" -eq 1 && -d "$dir" ]]; then

        echo "[clone] --force: removing old vllm-ascend"
        echo "        $dir"

        rm -rf "$dir"

    fi


    # -------------------------------------------------------------------------
    # 第一次：
    #
    # 正常完整 clone。
    # -------------------------------------------------------------------------

    if [[ ! -d "$dir/.git" ]]; then

        echo
        echo "[clone] Normal cloning vLLM-Ascend."
        echo "[clone] Full repository/history will be downloaded."
        echo


        git clone \
            "$VLLM_ASCEND_URL" \
            "$dir"


    else

        echo
        echo "[clone] vLLM-Ascend already exists."
        echo "[clone] Skip clone."


        # ---------------------------------------------------------------------
        # 如果之前这个目录是旧脚本创建的 shallow repository，
        #
        # 这里恢复成完整 Git 历史。
        # ---------------------------------------------------------------------

        if [[ "$(
            git -C "$dir" rev-parse --is-shallow-repository
        )" == "true" ]]; then

            echo
            echo "[git] Existing vLLM-Ascend repository is shallow."
            echo "[git] Converting it to full repository..."


            git -C "$dir" fetch \
                --unshallow \
                origin

        else

            echo
            echo "[git] Fetching latest remote refs..."

            git -C "$dir" fetch \
                origin \
                --tags

        fi

    fi


    # -------------------------------------------------------------------------
    # 检查 commit
    # -------------------------------------------------------------------------

    if ! git -C "$dir" cat-file \
        -e "${VLLM_ASCEND_COMMIT}^{commit}" \
        2>/dev/null; then

        echo
        echo "[git] Commit not available locally."
        echo "[git] Fetching the exact vLLM-Ascend commit..."


        git -C "$dir" fetch \
            origin \
            "$VLLM_ASCEND_COMMIT"


        if ! git -C "$dir" cat-file \
            -e "${VLLM_ASCEND_COMMIT}^{commit}" \
            2>/dev/null; then

            echo
            echo "[ERROR] Cannot find vLLM-Ascend commit:"
            echo "        $VLLM_ASCEND_COMMIT"

            exit 1

        fi

    fi


    # -------------------------------------------------------------------------
    # checkout commit
    # -------------------------------------------------------------------------

    echo
    echo "[git] Checkout vLLM-Ascend commit:"
    echo "      $VLLM_ASCEND_COMMIT"


    git -C "$dir" checkout \
        --detach \
        "$VLLM_ASCEND_COMMIT"


    local actual_head

    actual_head="$(git -C "$dir" rev-parse HEAD)"

    if [[ "$actual_head" != "$VLLM_ASCEND_COMMIT" ]]; then
        echo "[ERROR] vLLM-Ascend HEAD mismatch."
        echo "        expected: $VLLM_ASCEND_COMMIT"
        echo "        actual  : $actual_head"
        exit 1
    fi


    echo
    echo "[git] vLLM-Ascend HEAD:"

    git -C "$dir" log \
        --oneline \
        -1


    echo
}


# =============================================================================
# 10. Clone afd-plugin
#
# afd-plugin：
#
#   正常 git clone
#
# 不使用：
#
#   --depth
#   --single-branch
#
#
# 即正常下载完整仓库。
#
#
# clone 完以后：
#
#   checkout main
#
# 仓库已存在：
#
#   fetch origin
#       ↓
#   checkout main
#       ↓
#   pull --ff-only origin main
#
# =============================================================================

clone_afd_plugin()
{
    local dir="$ROOT/afd-plugin"


    echo
    echo "-------------------------------------------------------------------"
    echo "[repo] afd-plugin"
    echo "[repo] URL    : $AFD_PLUGIN_URL"
    echo "[repo] branch : $AFD_PLUGIN_BRANCH"
    echo "[repo] clone  : normal full git clone"
    echo "-------------------------------------------------------------------"


    # -------------------------------------------------------------------------
    # --force
    # -------------------------------------------------------------------------

    if [[ "$FORCE" -eq 1 && -d "$dir" ]]; then

        echo "[clone] --force: removing old afd-plugin"
        echo "        $dir"

        rm -rf "$dir"

    fi


    # -------------------------------------------------------------------------
    # 第一次：
    #
    # 正常完整 clone。
    # -------------------------------------------------------------------------

    if [[ ! -d "$dir/.git" ]]; then

        echo
        echo "[clone] Normal cloning afd-plugin."
        echo "[clone] Full repository/history will be downloaded."
        echo


        git clone \
            "$AFD_PLUGIN_URL" \
            "$dir"


    else

        echo
        echo "[clone] afd-plugin already exists."
        echo "[clone] Skip clone."


        # ---------------------------------------------------------------------
        # 如果之前是 shallow clone，
        #
        # 转成完整仓库。
        # ---------------------------------------------------------------------

        if [[ "$(
            git -C "$dir" rev-parse --is-shallow-repository
        )" == "true" ]]; then

            echo
            echo "[git] Existing afd-plugin repository is shallow."
            echo "[git] Converting it to full repository..."


            git -C "$dir" fetch \
                --unshallow \
                origin

        else

            echo
            echo "[git] Fetching latest remote refs..."

            git -C "$dir" fetch \
                origin \
                --tags

        fi

    fi


    # -------------------------------------------------------------------------
    # checkout main
    # -------------------------------------------------------------------------

    echo
    echo "[git] Checkout afd-plugin branch:"
    echo "      $AFD_PLUGIN_BRANCH"


    # 本地没有 main 时，基于 origin/main 创建。
    if git -C "$dir" show-ref \
        --verify \
        --quiet \
        "refs/heads/$AFD_PLUGIN_BRANCH"; then


        git -C "$dir" checkout \
            "$AFD_PLUGIN_BRANCH"


    else

        git -C "$dir" checkout \
            -b "$AFD_PLUGIN_BRANCH" \
            "origin/$AFD_PLUGIN_BRANCH"

    fi


    # -------------------------------------------------------------------------
    # 只允许 fast-forward。
    #
    # 如果本地 main 出现自己额外的 commit，
    # 不允许脚本自动 merge。
    # -------------------------------------------------------------------------

    git -C "$dir" pull \
        --ff-only \
        origin \
        "$AFD_PLUGIN_BRANCH"


    echo
    echo "[git] afd-plugin HEAD:"

    git -C "$dir" log \
        --oneline \
        -1


    echo
}


# =============================================================================
# 11. Clone / Checkout
# =============================================================================

step "1/5 clone + checkout 三个仓库"


clone_vllm

clone_vllm_ascend

# 86f638ed already contains the upstream SAS metadata sizing fix.
# The 7dcdb690 backport manifest remains available only for explicit 0.34 reproduction.

clone_afd_plugin

# Check the plugin's declared vLLM target before installing any packages.
# Existing checkouts retain their origin; a stale fork must not silently mix stacks.
python3 - "$ROOT/afd-plugin/pyproject.toml" "${VLLM_REF#v}" <<'PY'
from pathlib import Path
import sys
import tomllib

project = tomllib.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["project"]
requirements = project.get("optional-dependencies", {}).get("vllm", [])
expected = f"vllm=={sys.argv[2]}"
if expected not in (item.replace(" ", "") for item in requirements):
    raise SystemExit(
        f"[ERROR] afd-plugin checkout does not declare {expected}: {requirements}. "
        "An existing fork/checkout may still target 0.34. Select a matching 0.36 "
        "source in a separate AFD_ROOT; this script does not rewrite existing remotes."
    )
print(f"[afd-plugin] declared target matches {expected}")
PY


# =============================================================================
# 12. Repository Summary
# =============================================================================

echo
echo "==================================================================="
echo "Repository summary"
echo "==================================================================="


echo
echo "[vllm]"
git -C "$ROOT/vllm" log \
    --oneline \
    -1


echo
echo "[vllm-ascend]"
git -C "$ROOT/vllm-ascend" log \
    --oneline \
    -1


echo
echo "[afd-plugin]"
git -C "$ROOT/afd-plugin" log \
    --oneline \
    -1


echo


# =============================================================================
# 13. Build Stamp
#
# need_build：
#
#   return 0
#     → 需要 build
#
#   return 1
#     → 已经 build，可以 skip
#
#
# 判断：
#
#   当前 Git HEAD + SOC_VERSION
#
#       VS
#
#   stamp 中保存的 HEAD + SOC_VERSION
#
# =============================================================================

need_build()
{
    local repo="$1"
    local stamp="$2"

    local current_head


    current_head="$(
        git -C "$repo" rev-parse HEAD
    )"


    # --force 永远重新 build
    if [[ "$FORCE" -eq 1 ]]; then
        return 0
    fi


    # stamp 不存在：
    #
    # 说明还没成功 build 过。
    if [[ ! -f "$stamp" ]]; then
        return 0
    fi


    local built_head

    built_head="$(head -n 1 "$stamp")"
    local built_soc
    built_soc="$(sed -n 's/^soc=//p' "$stamp")"
    local built_diff current_diff
    built_diff="$(sed -n 's/^diff=//p' "$stamp")"
    current_diff="$(git -C "$repo" diff --binary HEAD | sha256sum | cut -d ' ' -f 1)"


    # 芯片改变或旧 stamp 缺少 SOC 时必须重编，避免修正环境后仍跳过旧产物。
    if [[ "$current_head" != "$built_head" || "$SOC_VERSION" != "$built_soc" || "$current_diff" != "$built_diff" ]]; then
        return 0
    fi


    # HEAD 和 SOC 均相同：
    #
    # 已经 build。
    return 1
}


write_stamp()
{
    local repo="$1"
    local stamp="$2"


    # build 成功以后调用。
    #
    # 第一行保留 HEAD，第二行记录本次实际编译使用的 SOC。
    {
        git -C "$repo" rev-parse HEAD
        printf 'soc=%s\n' "$SOC_VERSION"
        printf 'diff=%s\n' "$(git -C "$repo" diff --binary HEAD | sha256sum | cut -d ' ' -f 1)"
    } > "$stamp"
}


# 固定 Ascend commit 依赖的 Triton 大包必须先完整落盘，不能交给 pip 裸拉。
_ensure_triton_ascend()
{
    local version='3.6.0+dev20261215'
    local name
    local cache="${AFD_WHEEL_CACHE:-$ROOT/.cache/wheels}"
    local url="${TRITON_ASCEND_WHEEL_URL:-}"
    local size="${TRITON_ASCEND_WHEEL_SIZE:-}"
    if python3 - "$version" <<'PY'
from importlib.metadata import PackageNotFoundError, version
import sys
try:
    installed = version("triton-ascend")
except PackageNotFoundError:
    sys.exit(1)
sys.exit(0 if installed == sys.argv[1] else 1)
PY
    then
        echo "[triton-ascend] 已安装 $version，跳过下载和安装。"
        return 0
    fi
    if [[ -z "$url" || ! "$size" =~ ^[1-9][0-9]*$ ]]; then
        echo "[ERROR] 需要 triton-ascend==$version。请使用已包含精确版本的镜像，或设置匹配 Python/ABI/平台的 TRITON_ASCEND_WHEEL_URL 和真实 TRITON_ASCEND_WHEEL_SIZE。" >&2
        return 1
    fi
    # Retain/decode the complete wheel filename so pip checks its real ABI/platform.
    name="$(python3 - "$url" <<'PY'
from pathlib import PurePosixPath
from urllib.parse import unquote, urlsplit
import sys
print(PurePosixPath(unquote(urlsplit(sys.argv[1]).path)).name)
PY
)" || return 1
    if [[ "$name" != triton_ascend-"$version"-*.whl ]]; then
        echo "[ERROR] URL 必须指向 triton_ascend-$version 的完整 wheel 文件。" >&2
        return 1
    fi
    if [[ ! -f "$BUILD_SCRIPT_DIR/fetch_whl.sh" ]]; then
        echo '[ERROR] 缺少 fetch_whl.sh，请同步完整 shell-utils/scripts 目录后重试。' >&2
        return 1
    fi
    mkdir -p "$cache" || return 1
    bash "$BUILD_SCRIPT_DIR/fetch_whl.sh" "$url" "$cache/$name" "$size" \
        "${TRITON_ASCEND_WHEEL_SHA256:-}" || return 1
    python3 -m pip install --no-index --no-deps "$cache/$name" || return 1
    python3 - "$version" <<'PY'
from importlib.metadata import version
import sys
installed = version("triton-ascend")
if installed != sys.argv[1]:
    raise SystemExit("[ERROR] Triton 安装版本不匹配：" + installed)
print("[triton-ascend] 本地 wheel 安装完成：" + installed)
PY
}

# =============================================================================
# 14. Build dependencies
# =============================================================================

echo
echo "[pip] Installing build dependencies..."


python3 -m pip install \
    setuptools-rust


# =============================================================================
# 15. Build vLLM
# =============================================================================

step "2/5 编译安装 vLLM empty"


VLLM_DIR="$ROOT/vllm"

VLLM_STAMP="$STAMP_DIR/vllm"


cd "$VLLM_DIR"


# -----------------------------------------------------------------------------
# 使用基础镜像已有的 torch。
#
# 防止构建 vLLM 时重新拉取 stock torch。
# -----------------------------------------------------------------------------

if [[ -f tools/use_existing_torch.py ]]; then

    TORCH_REUSE_SCRIPT="tools/use_existing_torch.py"

elif [[ -f use_existing_torch.py ]]; then

    TORCH_REUSE_SCRIPT="use_existing_torch.py"

else

    echo "[ERROR] use_existing_torch.py not found under tools/ or repository root:"
    echo "        $VLLM_DIR"

    exit 1

fi

echo "[vllm] Reusing existing torch stack..."

python3 "$TORCH_REUSE_SCRIPT"


# -----------------------------------------------------------------------------
# Build
# -----------------------------------------------------------------------------

if need_build \
    "$VLLM_DIR" \
    "$VLLM_STAMP"; then


    echo
    echo "[vllm] Building..."
    echo "[vllm] ref=$VLLM_REF"
    echo "[vllm] VLLM_TARGET_DEVICE=empty"
    echo


    VLLM_TARGET_DEVICE=empty \
    SETUPTOOLS_SCM_PRETEND_VERSION="${VLLM_REF#v}" \
    python3 -m pip install \
        -e . \
        --no-build-isolation


    write_stamp \
        "$VLLM_DIR" \
        "$VLLM_STAMP"


else

    echo
    echo "[vllm] Current Git HEAD has already been built."
    echo "[vllm] Skip build."

fi


# -----------------------------------------------------------------------------
# vLLM 安装过程可能修改 numpy / fastapi。
#
# 保持评测兼容的 NumPy；FastAPI 范围仍符合 86f638ed 的 requirements。
# -----------------------------------------------------------------------------

echo
echo "[vllm] Restoring numpy / fastapi..."


python3 -m pip install \
    "numpy==1.26.4" \
    "fastapi>=0.133.0,<0.137.0"


# -----------------------------------------------------------------------------
# Verify
# -----------------------------------------------------------------------------

python3 - <<'PY'
from importlib.metadata import version

# 此时 Ascend 尚未构建；import vllm 会自动加载已注册的 Ascend 插件，
# 可能访问重新 clone 后尚未生成的 _build_info.py。这里只检查安装元数据。
print("[vllm] installed version =", version("vllm"))
print("[vllm] full import check deferred until the complete stack is installed")
PY


# =============================================================================
# 16. Build vLLM-Ascend
# =============================================================================

step "3/5 编译安装 vLLM-Ascend"


VLLM_ASCEND_DIR="$ROOT/vllm-ascend"

VLLM_ASCEND_STAMP="$STAMP_DIR/vllm-ascend"


cd "$VLLM_ASCEND_DIR"


# -----------------------------------------------------------------------------
# torch_npu 检查
# -----------------------------------------------------------------------------

python3 - <<'PY'
import torch
import torch_npu

print("[vllm-ascend] torch_npu OK")

print(
    "[vllm-ascend] device =",
    torch.npu.get_device_name(0)
)
PY


# 某些基础镜像设置的 LD_PRELOAD
# 可能影响源码编译。
unset LD_PRELOAD || true

# 先预装精确版本，再进入 editable 依赖解析；下载失败则停止，不写成功 stamp。
_ensure_triton_ascend


# -----------------------------------------------------------------------------
# Build
# -----------------------------------------------------------------------------

if need_build \
    "$VLLM_ASCEND_DIR" \
    "$VLLM_ASCEND_STAMP"; then


    echo
    echo "[vllm-ascend] Building..."
    echo "[vllm-ascend] commit=$VLLM_ASCEND_COMMIT"
    echo "[vllm-ascend] SOC_VERSION=$SOC_VERSION"
    echo


    SOC_VERSION="$SOC_VERSION" \
    python3 -m pip install \
        -e . \
        --no-build-isolation


    write_stamp \
        "$VLLM_ASCEND_DIR" \
        "$VLLM_ASCEND_STAMP"


else

    echo
    echo "[vllm-ascend] Current Git HEAD has already been built."
    echo "[vllm-ascend] Skip build."

fi


# -----------------------------------------------------------------------------
# Verify
# -----------------------------------------------------------------------------

python3 - <<'PY'
import vllm_ascend

print("[vllm-ascend] import OK")

print(
    "[vllm-ascend] version =",
    getattr(vllm_ascend, "__version__", "unknown")
)
PY


# =============================================================================
# 17. Build afd-plugin
# =============================================================================

step "4/5 编译安装 afd-plugin"


AFD_PLUGIN_DIR="$ROOT/afd-plugin"

AFD_PLUGIN_STAMP="$STAMP_DIR/afd-plugin"


cd "$AFD_PLUGIN_DIR"


# AFD 必须通过 Python 插件机制接入，不得修改 vLLM 或 vLLM-Ascend 的
# 已跟踪源码。记录安装前状态，安装完成后做严格对比。
VLLM_TREE_BEFORE="$(
    git -C "$VLLM_DIR" status --porcelain --untracked-files=no
)"

VLLM_ASCEND_TREE_BEFORE="$(
    git -C "$VLLM_ASCEND_DIR" status --porcelain --untracked-files=no
)"


if need_build \
    "$AFD_PLUGIN_DIR" \
    "$AFD_PLUGIN_STAMP"; then


    echo
    echo "[afd-plugin] Building..."
    echo "[afd-plugin] branch=$AFD_PLUGIN_BRANCH"
    echo "[afd-plugin] SOC_VERSION=$SOC_VERSION"
    echo


    SOC_VERSION="$SOC_VERSION" \
    python3 -m pip install \
        -e . \
        --no-build-isolation


    write_stamp \
        "$AFD_PLUGIN_DIR" \
        "$AFD_PLUGIN_STAMP"


else

    echo
    echo "[afd-plugin] Current Git HEAD has already been built."
    echo "[afd-plugin] Skip build."

fi


VLLM_TREE_AFTER="$(
    git -C "$VLLM_DIR" status --porcelain --untracked-files=no
)"

VLLM_ASCEND_TREE_AFTER="$(
    git -C "$VLLM_ASCEND_DIR" status --porcelain --untracked-files=no
)"

if [[ "$VLLM_TREE_AFTER" != "$VLLM_TREE_BEFORE" ]]; then
    echo "[ERROR] afd-plugin installation modified tracked vLLM source files."
    git -C "$VLLM_DIR" status --short
    exit 1
fi

if [[ "$VLLM_ASCEND_TREE_AFTER" != "$VLLM_ASCEND_TREE_BEFORE" ]]; then
    echo "[ERROR] afd-plugin installation modified tracked vLLM-Ascend source files."
    git -C "$VLLM_ASCEND_DIR" status --short
    exit 1
fi

echo "[afd-plugin] Verified: vLLM source trees were not modified."


# -----------------------------------------------------------------------------
# Verify
# -----------------------------------------------------------------------------

python3 - <<'PY'
from importlib.metadata import entry_points

import afd_plugin

print("[afd-plugin] import OK")

print(
    "[afd-plugin] version =",
    getattr(afd_plugin, "__version__", "unknown")
)

plugins = {
    ep.name: ep.value
    for ep in entry_points(group="vllm.general_plugins")
}

actual = plugins.get("afd")
expected = "afd_plugin:register_afd"

if actual != expected:
    raise RuntimeError(
        "AFD vllm.general_plugins entry point mismatch: "
        f"expected={expected!r}, actual={actual!r}"
    )

print("[afd-plugin] entry point =", f"afd -> {actual}")
PY


# =============================================================================
# 18. 最终验证
# =============================================================================

step "5/5 验证完整 AFD 环境"


# -----------------------------------------------------------------------------
# Git HEAD
# -----------------------------------------------------------------------------

echo "---------------- Git HEAD ----------------"
echo


printf "%-18s " "vllm:"

git -C "$ROOT/vllm" \
    rev-parse \
    --short HEAD


printf "%-18s " "vllm-ascend:"

git -C "$ROOT/vllm-ascend" \
    rev-parse \
    --short HEAD


printf "%-18s " "afd-plugin:"

git -C "$ROOT/afd-plugin" \
    rev-parse \
    --short HEAD


# -----------------------------------------------------------------------------
# Python packages
# -----------------------------------------------------------------------------

echo
echo "---------------- Python packages ----------------"
echo


python3 -m pip show \
    vllm \
    vllm-ascend \
    vllm-afd-plugin \
    torch \
    torch-npu \
    triton-ascend \
    2>/dev/null \
    | grep -E \
        "^(Name|Version|Editable project location):" \
    || true


# -----------------------------------------------------------------------------
# Import check
# -----------------------------------------------------------------------------

echo
echo "---------------- Import check ----------------"
echo


python3 - <<'PY'
import torch
import torch_npu
import vllm
import vllm_ascend
import afd_plugin

print(
    "torch       :",
    torch.__version__
)

print(
    "torch_npu   :",
    torch_npu.__version__
)

print(
    "vllm        :",
    getattr(vllm, "__version__", "unknown")
)

print(
    "vllm_ascend :",
    getattr(vllm_ascend, "__version__", "unknown")
)

print(
    "afd_plugin  :",
    getattr(afd_plugin, "__version__", "unknown")
)

print()

print(
    "NPU         :",
    torch.npu.get_device_name(0)
)
PY


# -----------------------------------------------------------------------------
# AFD custom ops
# -----------------------------------------------------------------------------

echo
echo "---------------- AFD ops ----------------"
echo


cd "$AFD_PLUGIN_DIR"


python3 - <<'PY'
import torch
import torch_npu

from afd_plugin.compat.npu import ensure_afd_ascend_ops_loaded

ensure_afd_ascend_ops_loaded()

print("AFD_OPS_OK")
PY


# -----------------------------------------------------------------------------
# a2e / e2a 编译产物
# -----------------------------------------------------------------------------

echo
echo "---------------- AFD custom-op artifacts ----------------"
echo


AFD_OP_ROOT="afd_plugin/_cann_ops_custom/vendors/afd-plugin"


if [[ -f "$AFD_OP_ROOT/op_api/lib/libafd_cust_opapi.so" || -f "$AFD_OP_ROOT/op_api/lib/libcust_opapi.so" ]]; then

    echo "[OK] custom-op API library (libafd_cust_opapi.so or legacy libcust_opapi.so)"

else

    echo "[WARN] custom-op API library not found"

fi


for op in a2e e2a; do

    OP_DIR="$AFD_OP_ROOT/op_impl/ai_core/tbe/kernel/ascend950/$op"


    if [[ -d "$OP_DIR" ]] && \
       find "$OP_DIR" \
           -mindepth 1 \
           -print \
           -quit \
           2>/dev/null \
       | grep -q .; then

        echo "[OK] ascend950/$op"

    else

        echo "[WARN] ascend950/$op kernel not found"

    fi

done


# =============================================================================
# 19. 完成
# =============================================================================

echo
echo "==================================================================="
echo "AFD build completed"
echo "==================================================================="


echo
echo "Source root:"
echo "  $ROOT"


echo
echo "SOC_VERSION:"
echo "  $SOC_VERSION"


echo
echo "Clone strategy:"


echo
echo "  vllm:"
echo "    ref   = $VLLM_REF"
echo "    commit= $VLLM_COMMIT"
echo "    depth = 1"
echo "    only v0.36.0 is downloaded"


echo
echo "  vllm-ascend:"
echo "    clone  = normal full git clone"
echo "    commit = $VLLM_ASCEND_COMMIT"


echo
echo "  afd-plugin:"
echo "    clone  = normal full git clone"
echo "    branch = $AFD_PLUGIN_BRANCH"


echo
echo "Build log:"
echo "  $LOG"


echo
echo "Build stamps:"
echo "  $STAMP_DIR"


echo
echo "==================================================================="
