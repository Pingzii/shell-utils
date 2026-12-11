# KB-015 · 大wheel下载超时或半包

| 字段 | 内容 |
| --- | --- |
| 阶段 | P2 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | 可信来源的大wheel下载及fetch_whl.sh缓存 |

## 现象与搜索词

下载超时、`.part` 留存、大小不符、ZIP CRC或wheel METADATA失败。

## 诊断与原因

核对实际URL、预期字节数、可用hash、代理和缓存状态。下载失败不等于整个源码或编译产物无效，半包不能交给pip安装。

## 处理与复验

按[续传说明](../docs/wheel_download.md)使用真实工具接口，变量必须先从可信版本配置取得：

```bash
PROXY_INSECURE_SSL=0 bash scripts/fetch_whl.sh "$WHEEL_URL" "$WHEEL_OUTPUT" "$EXPECTED_BYTES" "$EXPECTED_SHA256"
```

第四参数只在hash已知时传入；未知时用三参数并记录较弱校验。先续传和验证，不因下载失败就force清源码。工具只适用于wheel，不是通用third-party下载器。
复验大小、CRC/METADATA及可用hash，保留下载和验证日志。来源不可信或验证失败时停止安装。

## 验证历史与来源

从构建skill的错误恢复段迁出；实现见[fetch_whl.sh](../scripts/fetch_whl.sh)，本次未新增真实网络下载验证。
