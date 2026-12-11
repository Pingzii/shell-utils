# KB-013 · 代理路由或TLS失败

| 字段 | 内容 |
| --- | --- |
| 阶段 | P0/P1/P2 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | HTTPS、宿主/容器代理、host或bridge网络 |

## 现象与搜索词

代理不可达、连接超时、认证失败、certificate错误；宿主能访问但bridge容器不能访问。

## 诊断与原因

区分端点解析、网络路由、认证和CA信任链。host loopback和bridge容器loopback不是同一地址；代理输出了端点也不等于链路已验证。只看脱敏配置来源，不分享认证URL。

## 处理与复验

先读[代理说明](../docs/proxy.md)；可用 `scripts/resolve_proxy_ip.sh --no-cache --deadline 10` 核对当前端点。按真实路由修复host/bridge访问，source代理时按任务策略保留TLS验证。
`AFD_ALLOW_NO_PROXY=1` 允许配置失败后继续，仍会尝试加载代理，不是强制离线开关。当前build/preflight存在隐式TLS设置，执行前按已有授权核对，不能为联网而自行关闭校验。
在真正执行构建/下载的会话复验目标访问，认证传播另见[KB-004](KB-004-proxy-auth.md)。若是Python导入报动态库符号错误，转[KB-014](KB-014-openssl.md)，不是证书问题。

## 验证历史与来源

从旧skill排障索引迁出，命令和副作用根据当前[resolver](../scripts/resolve_proxy_ip.sh)、[proxy](../scripts/proxy.sh)及文档核对；不是新增设备案例或通用网络修复承诺。
