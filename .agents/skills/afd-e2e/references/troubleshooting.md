# 故障定位：先证据，再有限修正

| 现象 | 先检查 | 可用入口与停止条件 |
| --- | --- | --- |
| 无 NPU / SOC 不符 | 宿主 npu-smi、容器 devices/driver/CANN，实际可见卡 | 容器内 source detect_soc.sh；不猜 SOC、不沿用镜像 ENV。无资源授权则停止 |
| OPENSSL/EVP_md2 | /usr/lib64 挂载、LD_LIBRARY_PATH/LD_PRELOAD、Python ssl | afd_ssl_fix.sh check/print；apply 前确认范围。不要删宿主 libssl |
| HTTPS/代理失败 | 端点路由、认证、CA、host/bridge loopback | resolve_proxy_ip.sh --no-cache --deadline 10；source proxy.sh 显式保留 TLS；preflight 有隐式 TLS 降级，先授权 |
| 大 wheel 半包/超时 | 下载源、缓存 .part、ZIP CRC、METADATA/hash | fetch_whl.sh 重试续传；别把半文件喂给 pip，不必 force 重建 |
| build stamp 命中但 import 错 | 当前容器包实际加载路径、源码 HEAD、SOC/ABI | stamp 不充分；新容器可能未安装。授权后重建/重装并保存实际版本 |
| AFD_OPS_OK 但 kernel 缺失 | 真实加载库、SOC kernel 文件和 mode/dtype 能力 | build 对部分缺产物只 WARN；P2 不能通过 |
| FFN 启动不返回 | 是否正在等 Attention 入组，首次错误、connector 地址 | F 启动后启动 A，再判双侧 ready；不把固定 sleep 当验收 |
| 握手/通信卡住 | 两端 mode/gate/stage/rank、端口、版本、HCCL | 检查配置一致；不靠杀所有 python 解决；保留各 rank 日志 |
| OOM / Engram shm 不足 | 权重大小/卡数、KV/context、宿主与容器 shm | 用户确认资源后调整；不擅自关 Engram 或占其他卡 |
| API PASS 但没最终答案 | content/reasoning/finish_reason、输出预算 | smoke 允许 reasoning-only，P4 需另核对最终 content；不能当 accuracy |
| GSM8K 低分 | 实际1319/子集、prompt/few-shot、截断、checkpoint、采样 | 同参数对照，检查逐题失败；低于标准就阻断 P6 |
| 性能突变 | total vs output tokens、失败、tokenizer开销、stream、并发、版本/热身 | 当前 runner 非流式；先统一口径，不拿 TTFT=E2EL 当首 token |
| profiler 数据不一致 | 窗口/count/stream/clock、decode vs prefill负载 | 没有原始 trace/跨设备对齐就只列假设；profiler-on 不回写正式基线 |

常用脚本的错误码以当前实现为准：preflight 0/2/3；SSL repair 还可能返回4；proxy resolver 0/1/2；discover_vllm_model.py 0/2；通用 Bash 的 `set -e` 可能透传底层非零码，不能假设所有失败都是1。
