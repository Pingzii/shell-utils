---
name: afd-container
description: "Inspect an Ascend host and create or reuse an AFD container with verified SOC, mounts, NPU ownership, SSL and shared memory. Use for container setup or environment triage."
---

# AFD 容器与宿主检查

## 场景、输入与前置
独立建容器/复用/排障，或总控 P0/P1。输入宿主、用户、镜像 digest、容器名、工作目录、网络方式、设备预约、端口、共享内存预算。
读取 [公共契约](../afd-e2e/references/run-contract.md) 和 [授权边界](../afd-e2e/references/safety.md)。在目标 Linux 宿主执行，不把蓝区 Windows 检查当 NPU 证据。

## 标准流程与命令
从完整仓库根目录开始；先查看脚本，不用无参数执行探测。
```bash
cd "$SHELL_UTILS_ROOT"
npu-smi info
docker version
docker image inspect "$IMAGE" --format '{{.Id}}'
docker ps --format '{{.ID}} {{.Names}} {{.Status}}'
ss -ltn
```
核实所选卡的占用、归属和授权；空闲不等于获准使用。记录 host SOC，进容器后用探测脚本核对，不接受镜像 ENV 作为芯片证据。P0 通过才创建/启动容器。

先读取 `scripts/create_container.sh` 的完整 `docker run` 段和工作目录部署逻辑。
当前脚本固定暴露 0–7、privileged、2g shm，并挂载宿主 `/usr/lib64`；它不是通用设备隔离器。只有这些资源和挂载均获授权且适合该机器才调用，否则复用已正确隔离的容器或记录 Gap。
```bash
# 先设置保留 TLS 的代理策略；凭据只走已有隐藏输入/环境，不写命令日志。
export PROXY_INSECURE_SSL=0 AFD_PROXY_SAVE_CRED=0
AFD_HOME_NAME="$WORKSPACE_NAME" bash scripts/create_container.sh "$IMAGE" "$CONTAINER" host --no-enter
# bridge 形式（同样会交互进入容器；逐项确认服务确实监听可映射地址）：
# AFD_HOME_NAME="$WORKSPACE_NAME" bash scripts/create_container.sh "$IMAGE" "$CONTAINER" port 2222:22 18000:18000
```
它会创建/启动已有同名容器、部署工具、配置用户 pip/Git 和 `.bashrc`。`--no-enter` 在初始化完成后返回；无TTY时也返回，交互使用可省略该参数。返回后核对容器状态及初始化产物，不以固定timeout代替验收。不得调用内部 `--inside-container` 绕过前置条件。
代理仅有宿主环境时，脚本将本次认证环境传入初始化的docker exec；`AFD_PROXY_SAVE_CRED=0` 不写入新Git代理凭据或Docker持久环境。后续独立docker exec仍须按需传入环境，不能假定自动继承宿主或首次初始化会话。

容器内，同一 shell：
```bash
cd "$SHELL_UTILS_ROOT"
source scripts/detect_soc.sh
python3 -c 'import ssl,sys; print(sys.version); print(ssl.OPENSSL_VERSION)'
c++ --version
df -h /dev/shm
npu-smi info
```
再记录挂载、容器 ID/image digest、Python/CANN/编译器版本及探测 SOC。`/dev/shm` 预算按模型与宿主内存选择，不照抄脚本提示的 512g；只有明确授权才做 remount/工具链修改。不要盲目执行 C++ 目录软链接修复。
按本次所选工具核对容器内依赖；例如后续使用perf_matrix.py时确认`ss -ltnpH`可执行，宿主有该命令不代表容器也有。已有安装授权时补齐必要依赖并记录变化，故障处理按问题库执行。

仅当场景明确依赖设备核访问注册宿主内存时，在已分配的空闲NPU上运行`scripts/check_host_uva.py`并核对退出码及`HOST_UVA_OK`。该工具会执行真实kernel，不是只读环境检查；未通过时停止依赖该能力的验收。版本条件、错误判读和复验方法见[问题库条目](../../../knowledge-base/KB-022-host-uva.md)。

## 异常与处理
遇错先查[问题库](../../../knowledge-base/README.md)，按公共契约保存证据、复验并回写。资源或前置条件不符时停在P0/P1，不擅自扩大资源或修改其他容器。

## 验收与输出
P0：资源已检查且配置完整；P1：容器内实际设备、SOC、Python SSL、CANN、编译器和 shm 均满足目标。
保存脱敏检查输出至 `logs/container.log`、`evidence/container.json`；结果中写 `checks.container_ready=true` 仅表示这些实测检查通过。
已有容器复用同样要验收。授权范围、实际写入和回滚方法写入 interventions；格式见公共契约。

## 索引
[场景契约](../../../docs/scenario-contract.md)、[代理](../../../docs/proxy.md)、[SSL](../../../docs/afd_preflight.md)。
