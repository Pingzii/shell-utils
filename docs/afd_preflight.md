# AFD 构建前 SSL 扫描

在实际编译的容器内，从 shell-utils 仓库根目录，用同一个 shell 和环境运行：

```bash
bash scripts/afd_preflight.sh
bash scripts/afd_build_and_compile.sh --preflight-only
bash scripts/afd_build_and_compile.sh --force
```

`afd_build_and_compile.sh` 自动先扫描。识别到 OpenSSL 动态库错误时会自动尝试修复、加载隔离环境并重扫；复查通过才继续。其他错误或修复失败会停在源码删除、clone、pip 安装及编译之前。
单独运行 `afd_preflight.sh` 仍然只扫描。构建入口会自动调用 `afd_ssl_fix.sh apply`，将受管包装器和 env.sh 写入 AFD 目录的 `.ssl-repair/`；不覆盖系统库，不修改全局 Git 配置或 .bashrc。
这几个脚本统一位于 `scripts/`；单独复制时请将 `afd_preflight.sh`、`afd_ssl_fix.sh`、`detect_soc.sh` 和构建脚本放在同一目录。
日志位于 AFD 根目录的 `logs/afd_build_all.log`，最新扫描报告位于 `logs/afd_preflight.json`。

## 扫描内容

当前远端探测跟随 [0.36 构建目标](afd_build_target.md)：vLLM tag `v0.36.0`、
上游 vLLM-Ascend/main 和 afd-plugin/main。可达性不是精确 commit/依赖兼容性验证；
torch/torch-npu 的精确版本由完整构建入口在源码 clone/清理/安装前检查。

- 当前 Python 的 `import ssl`、urllib.request、OpenSSL 版本与 _ssl 路径。
- Git / curl / CMake 运行，以及 Git 的 HTTPS helper 动态库加载。
- ldd 可用时记录 libcrypto / libssl 路径与缺失符号；失败时对比移除 LD_LIBRARY_PATH / LD_PRELOAD 的运行结果，仅诊断，不自动修复。
- 默认访问三个实际构建仓库；Python / curl 探测 makeself，CMake 探测固定 vLLM-Ascend commit 中的 abseil / makeself 下载地址。
- CMake 用 file(DOWNLOAD) 发起范围请求，验证编译中途才触发的 HTTPS 路径。
- Git / CMake 证书校验仍关闭；动态库必须能加载。关闭证书校验不能修复 OpenSSL 符号缺失。

每个探测默认超时 20 秒（`--timeout 1～120`），总耗时取决于探测数量。
通过仅代表扫描时上述通路可用，不保证以后网络不变化、依赖已缓存或完整编译/推理一定成功。

## 单独扫描与离线环境

```bash
# 只检查本地 SSL 和动态库
bash scripts/afd_preflight.sh --no-net

# 构建时跳过网络探测，本地 SSL 检查仍然必须通过
AFD_PREFLIGHT_NET=0 bash scripts/afd_build_and_compile.sh --force

# 保存 JSON 并选择 Python
bash scripts/afd_preflight.sh --python python3 --json runs/preflight.json

# 宿主机入口
bash scripts/afd_preflight.sh -c afd-sym-ep
```

宿主机入口使用 docker exec 默认环境，不自动 source /etc/profile 或 .bashrc。
若构建前手动 source 过 ssl-libs/env.sh 或 CANN 配置，应在该 shell 内直接扫描；构建入口也会按实际环境再检查。
`-c ... --json PATH` 的报告保存在容器内。

退出码：0 通过；2 扫描失败；3 参数错误。

## 失败后处理

- `OPENSSL_* not found` / `EVP_md2` / `libcrypto.so`：检查容器的 /usr/lib64 挂载、LD_LIBRARY_PATH / LD_PRELOAD 和 ldd 结果，先确定哪个工具加载了哪套库。
- clean-env 探测成功时，为受影响的具体工具隔离库环境后重跑扫描；不要只修好 Python 却破坏 Git / curl。
- 网络失败时检查宿主 IPOP、代理映射及下载域名；扫描只显示代理变量是否设置，不输出认证信息。

此脚本针对构建 SSL / HTTPS 环境。空卡、服务端口、权重和固定 /dev/shm 容量不作为编译前硬门槛。

## 自动修复（在容器内运行构建）

`--preflight-only` 也会尝试 SSL 自动修复，但不会编译。默认无需增加参数：

```bash
bash scripts/afd_build_and_compile.sh --preflight-only
bash scripts/afd_build_and_compile.sh --force
```

自动修复仅针对 OPENSSL_*、EVP_md2、libcrypto / libssl 等动态库错误，不把超时、HTTP 错误、证书错误或缺包当作换库理由。
候选库来自 OPENSSL35_PATH、已缓存的镜像供体库、当前 /home/<AFD_HOME_NAME> 下的 ossl35 / ssl-libs，以及常见独立 OpenSSL 目录。
每套库都实际探测，不按目录名或猜测的版本选用。Python 保留原有 CANN 库路径并前置兼容 SSL 库；Git / curl 可分别清理库环境或使用匹配库；CMake 只裁掉独立 SSL 目录并保留 Ascend / CANN 路径，避免其子编译器丢失 CANN 库。
生成的包装器会再次执行验证；构建加载 env.sh 后还会重新进行完整扫描。只有全部通过才继续。
env.sh 只为当前构建调整 PATH，不向调用者 shell 全局导出 LD_LIBRARY_PATH。受管目录可用 AFD_SSL_STATE_DIR 自定义。

容器里没有任何匹配库，而且没有 Docker 权限时，脚本无法凭空生成兼容的二进制库，会明确停止。可在宿主机执行一次：

```bash
bash scripts/afd_ssl_fix.sh apply -c <容器名>
```

宿主机先尝试容器内现有库；仍缺少匹配库时，使用容器的不可变 `.Image` ID 启动无网络的临时供体，
从供体 Python 的 _ssl / ldd 结果找到真实 libssl.so.3 / libcrypto.so.3，解引用复制进目标容器缓存，随后自动验证并生成 env.sh。
不会假定库一定在 /usr/lib64，也不会给构建容器增加 Docker socket 挂载。
若构建 shell 中手动设置了 AFD_ROOT / AFD_SSL_STATE_DIR，宿主机命令须用 --state-dir 指定报错中打印的同一目录。
准备后在原构建 shell 重跑构建即可自动使用缓存。

独立诊断、预览、修复与撤销：

```bash
bash scripts/afd_ssl_fix.sh check
bash scripts/afd_ssl_fix.sh print
bash scripts/afd_ssl_fix.sh apply --candidate-dir /home/s00988495/ossl35
bash scripts/afd_ssl_fix.sh revert
```

`apply` 不写 .bashrc；单独执行后若需要当前终端生效，source 输出的 env.sh。
`revert` 只删除 managed.json 清单内的受管 env.sh 和包装器，保留兼容库、借用的历史目录及其他文件；已 source 过环境的终端应换一个新 shell。
