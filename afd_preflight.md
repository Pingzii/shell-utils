# AFD 构建前 SSL 扫描

在实际编译的容器内，用同一个 shell 和环境运行：

```bash
bash afd_preflight.sh
bash afd_build_and_compile.sh --preflight-only
bash afd_build_and_compile.sh --force
```

`afd_build_and_compile.sh` 自动先扫描；失败就停在源码删除、clone、pip 安装及编译之前。
扫描不安装软件、不换库、不修改全局 Git 配置或 .bashrc。
请将 `afd_preflight.sh`、`detect_soc.sh` 和构建脚本放在同一目录。
日志位于 AFD 根目录的 `logs/afd_build_all.log`，最新扫描报告位于 `logs/afd_preflight.json`。

## 扫描内容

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
bash afd_preflight.sh --no-net

# 构建时跳过网络探测，本地 SSL 检查仍然必须通过
AFD_PREFLIGHT_NET=0 bash afd_build_and_compile.sh --force

# 保存 JSON 并选择 Python
bash afd_preflight.sh --python python3 --json runs/preflight.json

# 宿主机入口
bash afd_preflight.sh -c afd-sym-ep
```

宿主机入口使用 docker exec 默认环境，不自动 source /etc/profile 或 .bashrc。
若构建前手动 source 过 ssl-libs/env.sh 或 CANN 配置，应在该 shell 内直接扫描；构建入口也会按实际环境再检查。
`-c ... --json PATH` 的报告保存在容器内。

退出码：0 通过；2 扫描失败；3 参数错误。

## 失败后处理

- `OPENSSL_* not found` / `EVP_md2` / `libcrypto.so`：检查容器的 /usr/lib64 挂载、LD_LIBRARY_PATH / LD_PRELOAD 和 ldd 结果，先确定哪个工具加载了哪套库。
- clean-env 探测成功时，为受影响的具体工具隔离库环境后重跑扫描；不要只修好 Python 却破坏 Git / curl。
- 网络失败时检查宿主 IPOP、代理映射及下载域名；扫描只显示代理变量是否设置，不输出认证信息。

此脚本针对构建 SSL / HTTPS 环境。空卡、服务端口、权重和固定 /dev/shm 容量不作为编译前硬门槛；不自动执行附件中的库替换 / revert 操作。
