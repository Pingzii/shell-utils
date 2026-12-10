#!/usr/bin/env bash
# 用途：通过 torch_npu 探测实际 Ascend 芯片，并在当前 shell 导出 SOC_VERSION。
# 执行位置：NPU 可见的 Ascend 容器内，当前目录为仓库根目录。
# 前提：python3、可 import 的 torch/torch_npu、至少一张可见 NPU。
# 使用示例：
#   source scripts/detect_soc.sh
#   printf '%s\n' "$SOC_VERSION"
# 或一次完成并只在成功时读取：
#   source scripts/detect_soc.sh && printf 'SOC_VERSION=%s\n' "$SOC_VERSION"
# 必须 source 才能保留变量；bash scripts/detect_soc.sh 只在子进程中设置它。
# 已有 SOC_VERSION 与探测结果不同会告警并覆盖；无设备/无法识别时失败，不猜默认值。
# 构建脚本会自动 source 本脚本；单独运行主要用于排查 SOC 选择。
#
#
# =============================================================================
# detect_soc.sh
#
# 功能：
#   1. 通过 torch_npu 探测当前 NPU SOC
#   2. 将结果转换为构建脚本需要的格式
#   3. 写入环境变量：
#
#        SOC_VERSION
#   每次均重新探测；已有环境值与实际芯片不符时告警并覆盖。
#   无 NPU、探测失败或名称无法识别时返回失败，不猜测默认 SOC。
#
#
# 示例：
#
#   Ascend950PR_957d
#
# 转换为：
#
#   ascend950pr_957d
#
#
# 使用方式：
#
#   source detect_soc.sh
#
# 或：
#
#   . detect_soc.sh
#
#
# 然后：
#
#   echo $SOC_VERSION
#
#
# 注意：
#
#   不建议：
#
#       bash detect_soc.sh
#
#   因为子 shell 中 export 的环境变量不会回写到当前 shell。
#
# =============================================================================


# -----------------------------------------------------------------------------
# 检查 python3
# -----------------------------------------------------------------------------

if ! command -v python3 >/dev/null 2>&1; then
    echo "[ERROR] python3 not found." >&2
    return 1 2>/dev/null || exit 1
fi


# -----------------------------------------------------------------------------
# 探测 SOC
# -----------------------------------------------------------------------------

if ! DETECTED_SOC="$(
python3 - <<'PY'
import re
import sys

try:
    import torch
    import torch_npu
except Exception as e:
    print(f"ERROR_IMPORT:{e}")
    sys.exit(0)

try:
    count = torch.npu.device_count()

    if count <= 0:
        print("ERROR_NO_NPU")
        sys.exit(0)

    name = torch.npu.get_device_name(0).strip()

    # 示例：
    #
    # Ascend950PR_957d
    #
    # ->
    #
    # ascend950pr_957d

    if not re.fullmatch(r"Ascend[A-Za-z0-9]+(?:_[A-Za-z0-9]+)?", name, re.IGNORECASE):
        raise ValueError(f"Unrecognized Ascend device name: {name!r}")

    print(name.lower())

except Exception as e:
    print(f"ERROR_DETECT:{e}")
PY
)"; then
    echo "[ERROR] SOC detection process failed; compilation must not continue." >&2
    return 1 2>/dev/null || exit 1
fi


# -----------------------------------------------------------------------------
# 错误处理
# -----------------------------------------------------------------------------

case "$DETECTED_SOC" in

    ERROR_IMPORT:*)
        echo "[ERROR] Failed to import torch / torch_npu." >&2
        echo "${DETECTED_SOC#ERROR_IMPORT:}" >&2
        return 1 2>/dev/null || exit 1
        ;;

    ERROR_NO_NPU)
        echo "[ERROR] No NPU detected." >&2
        return 1 2>/dev/null || exit 1
        ;;

    ERROR_DETECT:*)
        echo "[ERROR] Failed to detect SOC." >&2
        echo "${DETECTED_SOC#ERROR_DETECT:}" >&2
        return 1 2>/dev/null || exit 1
        ;;

    "")
        echo "[ERROR] SOC detection returned empty result." >&2
        return 1 2>/dev/null || exit 1
        ;;

esac


# -----------------------------------------------------------------------------
# 写入当前 shell 环境变量
# -----------------------------------------------------------------------------

if [[ -n "${SOC_VERSION:-}" && "$SOC_VERSION" != "$DETECTED_SOC" ]]; then
    echo "[WARN] Replacing SOC_VERSION=$SOC_VERSION from the environment with detected SOC_VERSION=$DETECTED_SOC." >&2
fi
export SOC_VERSION="$DETECTED_SOC"


# -----------------------------------------------------------------------------
# 打印结果
# -----------------------------------------------------------------------------

echo "============================================================"
echo "[INFO] SOC detection completed"
echo "============================================================"
echo
echo "SOC_VERSION=$SOC_VERSION"
echo
echo "Environment variable exported:"
echo "  SOC_VERSION"
echo
echo "============================================================"
