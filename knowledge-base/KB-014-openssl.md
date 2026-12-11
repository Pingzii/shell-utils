# KB-014 · OpenSSL动态库版本或符号冲突

| 字段 | 内容 |
| --- | --- |
| 阶段 | P0/P1/P2 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | 容器Python/_ssl受宿主库挂载或动态库搜索路径影响 |

## 现象与搜索词

`EVP_md2`、`OPENSSL_x.y.z not found`、`libcrypto` / `libssl` 版本错误，`import ssl` 即失败。

## 诊断与原因

核对实际Python、`/usr/lib64`等挂载、`LD_LIBRARY_PATH` / `LD_PRELOAD`和实际加载库。符号/ABI冲突与HTTPS证书错误不同；关闭TLS验证无法修复动态库链接。

## 处理与复验

先读[SSL/预检说明](../docs/afd_preflight.md)，按 `scripts/afd_ssl_fix.sh check` / `print` 进行诊断和方案预览。apply的状态目录、供体及其他副作用需要在任务已有授权内确认；不删除或覆盖宿主库。
复验目标Python的 `import ssl`、OpenSSL版本和实际HTTPS路径，保留隔离wrapper/env来源及回退方法。具体库来源与ABI按当前环境核对，不照抄其他机器的文件。

## 验证历史与来源

从原skill排障条目迁出，参见[隔离修复工具](../scripts/afd_ssl_fix.sh)和既有文档；本条不包含新的目标设备修复记录。
