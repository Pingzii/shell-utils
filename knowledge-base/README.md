# 问题库

Skill 保存执行流程、输入与验收要求；本目录保存可检索的报错、诊断、修复和验证记录。运行脚本是实际实现，问题库不替代当前版本的源码与接口。

## Agent 遇错时怎么用

1. 保存本轮的首次报错、阶段、实际版本和运行状态，再按下表或关键词检索。只读命中条目，不一次加载全库。
2. 核对条目的适用版本、环境和诊断条件。相同报错可能有不同原因；命中只提供候选路径，不自动证明根因。
3. 在本次已有授权范围内诊断和修复，按条目的复验要求检查，再将实际结果写回 run。改动源码、补丁或部署配置时遵守原有新 run 契约。
4. 出现新问题，或已有办法在新环境失效，按[维护规则](#持续更新)补充记录。问题库中的命令不增加停服、安装、删文件或发布权限。

从完整仓库根目录搜索；下面的关键词按实际报错替换，`rg` 无命中返回1，表示继续诊断：

```bash
cd "$SHELL_UTILS_ROOT"
rg -n -i -F -e 'expanded size' -e 'sas_metadata' knowledge-base
rg -n -i -F -e 'pkg_resources' knowledge-base
rg -n -F '| 阶段 | P7' knowledge-base
```

没有 `rg` 时用当前工具的文件搜索能力，先读索引再读相关文件。索引里的 `confirmed` 指条目所述问题已有可核对依据，**不代表每种修复都经过设备验收**；验证范围在条目内单列。

## 索引

状态：`confirmed` 已有原因/行为依据；`investigating` 根因待查；`reference` 排查或判读方法；`superseded` 已过时，保留并指向替代条目。

| ID | 阶段 | 现象 / 搜索词 | 状态 | 条目 |
| --- | --- | --- | --- | --- |
| KB-001 | P3 | expanded size、2048、1024、sas_metadata | confirmed | [DSA SAS metadata 尺寸不匹配](KB-001-sas-metadata-size.md) |
| KB-002 | P6 | pkg_resources、TMAN-CFG-001、synthetic_gen | confirmed | [AISBench 性能配置依赖缺失](KB-002-aisbench-pkg-resources.md) |
| KB-003 | P1 | create_container、不返回、timeout、RC=124 | confirmed | [非交互创建容器后不返回](KB-003-container-no-enter.md) |
| KB-004 | P1/P2 | AFD_PROXY_SAVE_CRED、gitconfig、docker exec、认证 | confirmed | [代理认证持久化与会话传递](KB-004-proxy-auth.md) |
| KB-005 | P3 | Free memory、HBM、重启后 OOM、残留 worker | confirmed | [失败启动后的进程残留](KB-005-worker-residue.md) |
| KB-006 | P0–P8 | File exists、init、logs、evidence | confirmed | [预取证目录无法初始化账本](KB-006-run-init.md) |
| KB-007 | P0–P8 | upstream gate is not passed、blocked | confirmed | [下游阻塞结果无法入账](KB-007-downstream-blocked.md) |
| KB-008 | P2 | libcust_opapi.so、libafd_cust_opapi.so、AFD_OPS_OK | confirmed | [算子库名与构建验收](KB-008-custom-ops.md) |
| KB-009 | P3 | docker exec -d、返回0、无日志、无进程 | investigating | [后台启动未真正执行](KB-009-background-start.md) |
| KB-010 | P7 | Step Id、采不到 decode、capture、schedule | reference | [Profiling 窗口与 step 缺失](KB-010-profile-window.md) |
| KB-011 | P7 | analyse、无进度、SSH timeout、缺 trace | reference | [离线解析与产物缺失](KB-011-profile-analysis.md) |
| KB-012 | P7 | E2a、A2e、43、padding、通信占比、重叠 | reference | [通信语义与性能归因误判](KB-012-profile-interpretation.md) |
| KB-013 | P0/P1/P2 | 代理不可达、loopback、HTTPS、certificate | reference | [代理路由与 TLS](KB-013-proxy-route-tls.md) |
| KB-014 | P0/P1/P2 | OPENSSL、EVP_md2、libcrypto、import ssl | reference | [OpenSSL 动态库冲突](KB-014-openssl.md) |
| KB-015 | P2 | wheel、半包、超时、CRC、.part | reference | [大 wheel 下载失败](KB-015-wheel-download.md) |
| KB-016 | P2 | stamp、import 错、源码已改但跳过构建 | reference | [构建缓存与安装身份不一致](KB-016-build-reuse.md) |
| KB-017 | P0/P1/P3 | 无 NPU、SOC_VERSION、shm、out of memory | reference | [设备、SOC 与内存条件不符](KB-017-device-memory.md) |
| KB-018 | P3 | FFN 不就绪、HCCL、握手、通信挂住 | reference | [双角色建组与握手停滞](KB-018-handshake.md) |
| KB-019 | P4/P5 | content 为空、reasoning、answer、finish_reason | reference | [答案、截断与精度异常](KB-019-accuracy-output.md) |
| KB-020 | P6 | 性能突变、total/output、热身、中位数、TTFT | reference | [性能比较口径不一致](KB-020-performance-comparison.md) |
| KB-021 | P6 | stream=False、general_chat、TTFT、TPOT、无POST、prefix caching | confirmed | [流式性能与服务身份的证据](KB-021-streaming-perf-evidence.md) |
| KB-022 | P1/P3 | host-UVA、507035、HostRegister、Engram、HOST_UVA_BROKEN | reference | [宿主内存设备访问检查失败](KB-022-host-uva.md) |
| KB-023 | P3/P6 | ss、iproute、iproute2、expected launcher、listener/ancestor | confirmed | [缺少ss导致服务身份误判](KB-023-missing-ss.md) |
| KB-024 | P3/P6/P7 | requires a CUDA device、VLLM_PLUGINS、ascend_model、模型注册 | confirmed | [原生混部漏掉Ascend模型插件](KB-024-native-model-plugin.md) |
| KB-025 | P6 | int object is not iterable、kv_tokens_per_replica、跑完才失败 | confirmed | [KV容量证据格式及前置校验](KB-025-kv-capacity-evidence.md) |

## 持续更新

- **先查重。** 同一机制在新版本复现，更新原条目的适用范围和验证历史；相同表象但不同根因则另建条目，互相链接。
- **先记录事实。** 用[模板](TEMPLATE.md)创建 `KB-NNN-short-name.md`，选择尚未占用的ID，并在本索引增加一行。提交前再次核对ID，避免并行记录重号。
- **区分验证层级。** 保留原始现象、假设和未知项；未验证根因用 `investigating`。修复分别记录源码/本地测试/设备实跑的结果，不能把代码检查写成设备通过。
- **保留闭环。** 写明本次源码SHA、补丁、依赖、复现条件、处理动作、复验标准及证据来源。失败方案也记录，避免下一次重复尝试。版本失效时更新范围，过时条目标记 `superseded` 并链接替代方案，不直接抹掉历史。
- **按权限回写。** 在任务已有的仓库写入范围内更新条目和索引；提交、推送遵循本次授权。仓库只读时，将同格式草稿保存为本轮 `evidence/issue-draft.md` 并在报告指向它，等待维护者收录。
- **公开内容脱敏。** 不提交账号、机器台账、真实地址、认证URL、访问密钥或原始私有日志。使用可共享的错误片段、证据摘要和经批准的链接；原始证据不可公开时明确说明可核验范围。

更新后执行 `python3 scripts/validate_agent_skills.py`，检查引用、条目索引及命令路径。该检查不代替复现与设备验收。问题条目保持在本目录，后续不要再把报错清单和历史修复追加进SKILL.md。
