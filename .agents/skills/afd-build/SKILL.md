---
name: afd-build
description: "Build or verify an AFD vLLM Ascend stack using existing scripts, actual SOC and operator evidence. Use for pinned builds, artifact reuse or build failures."
---

# AFD 依赖与构建

## 场景、输入与前置
用于总控 P2 或独立构建/复用。输入三仓 URL/ref/SHA、目标 SOC、Python/CANN/torch 栈、`AFD_ROOT`、容器身份、所需算子列表和已有日志/stamp。
读取 [公共契约](../afd-e2e/references/run-contract.md)、[安全边界](../afd-e2e/references/safety.md)。P1 必须已验收；确认代理与证书，不打印完整环境变量。

## 决策与执行
1. 读取 `scripts/afd_build_and_compile.sh` 当前版本配置、clone/删除、preflight 和验收段。它写死 vLLM/vLLM-Ascend pin 与插件分支，**不接受任意 ref/SHA 环境覆盖**。用户版本不同就先提出经过审核的脚本配置修改或人工 pinned build；禁止虚构 `--commit` 等参数。
2. 实际版本/加载路径/依赖与容器身份都一致才考虑复用。当前构建在固定源码基线上应用有来源/hash的兼容补丁，并将受跟踪的diff指纹纳入stamp；记录实际HEAD、补丁清单和dirty diff。stamp不能证明新容器已安装包，不能据此单独跳过安装。已包含修复的后续源码按Git祖先关系识别，不以提交日期或SHA大小判断兼容。
3. 当前 preflight 和 build 即使 `--no-net`/`--preflight-only` 也会设置 `GIT_SSL_NO_VERIFY=1`、`CMAKE_TLS_VERIFY=0`；build 的 preflight 还可能自动 apply SSL 隔离修复。**没有覆盖这些具体副作用的授权，不执行它们**，先做手工只读诊断并报告 TLS 开关 Gap。
```bash
cd "$SHELL_UTILS_ROOT"
source scripts/detect_soc.sh
python3 -m pip show torch torch-npu vllm vllm-ascend vllm-afd-plugin triton-ascend
bash scripts/afd_ssl_fix.sh check
bash scripts/afd_ssl_fix.sh print --state-dir "$AFD_ROOT/.ssl-repair"
# 以下仅在已授权当前 TLS/修复副作用后：
bash scripts/afd_preflight.sh --json "$RUN_DIR/evidence/preflight.json"
AFD_ROOT="$AFD_ROOT" bash scripts/afd_build_and_compile.sh --preflight-only
```
4. 首次构建脚本要求 `--force`，会删除源码目录。先核对目录绝对路径、dirty diff、已有资源，再取得 force/源码清理授权；新空目录也不悄悄忽略这个行为。无破坏性授权时保持 blocked。
```bash
# 仅在上述授权、SOC 和版本检查完成后运行：
set -o pipefail
AFD_ROOT="$AFD_ROOT" bash scripts/afd_build_and_compile.sh --force 2>&1 | tee "$RUN_DIR/logs/build.log"
# 已证实当前容器完整安装过，才可无 --force 重跑。
```
wheel 失败优先读 [续传说明](../../../docs/wheel_download.md)，重跑原命令；不是每次失败都 force。需要手工预取且 URL/大小由可信配置提供时：
```bash
PROXY_INSECURE_SSL=0 bash scripts/fetch_whl.sh "$WHEEL_URL" "$WHEEL_OUTPUT" "$EXPECTED_BYTES" "$EXPECTED_SHA256"
```
只有该文件确为 wheel 且 hash 已知才填最后参数；hash 未提供时用三参数形式并记录较弱校验。没有通用 third-party 预取入口，按构建错误里的真实依赖处理。

## 验收与输出
记录三仓完整 HEAD/dirty diff、包版本与 import 路径、实际 SOC、容器 image digest、CANN/torch ABI、所需算子/schema 和库。
在目标 NPU 环境按脚本现有验收接口执行：
```bash
python3 - <<'PY'
import torch, torch_npu
from afd_plugin.compat.npu import ensure_afd_ascend_ops_loaded
ensure_afd_ascend_ops_loaded()
print('AFD_OPS_OK')
PY
```
该 marker 不是全部验收：build 对缺少 kernel/库只 WARN，不保证非零退出。逐一核对 `$AFD_ROOT/afd-plugin/afd_plugin/_cann_ops_custom/vendors/afd-plugin` 下实际API库（当前 `op_api/lib/libafd_cust_opapi.so`，旧构建可能为 `libcust_opapi.so`）、实际 SOC 对应的 a2e/e2a kernel，以及目标版本 API 的实际加载/签名；文件存在不等于加载成功。
场景要求的传输 dtype/mode 还须核对构建的实际能力，schema 参数探针不能单独证明能力。若该版本 loader 路径已变，查该版本源码，不伪造替代函数。
P2 结果要求 marker、imports、required_ops、required_libraries 全部实际通过。失败保留完整脱敏日志和首次错误，不写成功 stamp/记录。

## 异常与授权
TLS 错误先修证书/代理，隔离修复先 print 后授权 apply；编译失败区分依赖下载、SOC、API/ABI 和内存，限定一次有证据的修正后重试。版本不符/安全开关缺失时报告 Gap，不能把“脚本完成”当构建可用。
[能力限制](../../../docs/agent-capabilities.md)、[构建排障](../../../docs/vllm_build_latest.md)。
