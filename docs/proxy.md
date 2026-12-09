# 代理自动解析与离线初始化

从仓库根目录执行：

~~~bash
source scripts/proxy.sh
bash scripts/resolve_proxy_ip.sh
~~~

解析顺序为显式 PROXY_IP、SSH_CLIENT 来源、127.0.0.1:18080 隧道、缓存。
主接口输出完整 host:port；PROXY_PORT 是解析器的输入，调用方使用最终 endpoint。
显式地址仍会校验和探测，不可用时不回退。自动结果不写回 PROXY_IP。
每次 source 会重新解析；失败清空 HTTP(S)、PIP 及 AFD endpoint 环境变量。
PROXY_PASSWORD、PROXY_USER、PROXY_INSECURE_SSL 的使用方式沿用原脚本。

## 离线创建或初始化

~~~bash
AFD_ALLOW_NO_PROXY=1 bash scripts/create_container.sh <IMAGE> <CONTAINER_NAME> host
~~~

值为1时，本次初始化跳过代理解析、探测和加载，清空代理环境变量；容器侧清除 Git 的旧全局代理配置。
该选项通过 docker exec 传入容器。镜像和构建所需资源仍须预先准备。
正常模式下代理失败直接停止；重新运行时省略该选项即可恢复正常代理初始化。

## 缓存与部署

create_container.sh 将解析器复制到 /home/<目录名>/，使用 -ef 避免复制同一文件。
宿主机和容器使用生成文件记录的同一 PROXY_CACHE 绝对路径；该路径必须位于容器已挂载的目录。
默认缓存位于宿主解析器目录的 .proxy_ip，可用 PROXY_CACHE 指定 /home 下的共享位置。
显式地址成功也更新缓存；通过临时文件和 rename 原子替换，权限为600。隧道候选不写长期缓存。
生成的 proxy.sh 带模板版本；旧文件变更前备份，相同内容重跑不重复备份。
GSM8K 自动部署和 AISBench 动态别名保持原有流程。
bridge 网络不能直接使用宿主机127.x隧道，请选择host网络或提供容器可达的代理地址。

## 探测和排障

~~~bash
bash scripts/resolve_proxy_ip.sh --deadline 5
bash scripts/resolve_proxy_ip.sh --check 127.0.0.1:18080
bash scripts/resolve_proxy_ip.sh --require-verify
~~~

TCP 和 HTTP 探测均受剩余时间预算约束，默认15秒，另有少量进程启动开销；需要 timeout 命令。
无 curl 时默认告警并降级为TCP；--require-verify 强制HTTP校验，即使同时给出 --no-verify。
HTTP 2xx/3xx/407 仅是疑似代理的筛选信号，不保证实际认证或转发成功。
--export 不导出 PROXY_IP；调用方须先检查解析器退出码，不能直接用 source <(...) 吞掉失败。
