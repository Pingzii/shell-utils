# 代理自动解析与离线初始化

从仓库根目录执行：

~~~bash
source scripts/proxy.sh
bash scripts/resolve_proxy_ip.sh
~~~

解析顺序为显式 PROXY_IP、SSH_CLIENT 来源、127.0.0.1:18080 隧道、缓存。
主接口输出完整 host:port；PROXY_PORT 是解析器的输入，调用方使用最终 endpoint。
显式地址仍会校验和探测，不可用时不回退。自动结果不写回 PROXY_IP。
每次 source 会重新解析；失败清空本次AFD endpoint结果，并恢复进入脚本前的代理/Git/pip状态，不能把失败刷新当成新代理已就绪。
PROXY_PASSWORD、PROXY_USER、PROXY_INSECURE_SSL 的使用方式沿用原脚本。

## 离线创建或初始化

~~~bash
AFD_ALLOW_NO_PROXY=1 bash scripts/create_container.sh <IMAGE> <CONTAINER_NAME> host
~~~

值为1时允许代理加载失败后继续初始化，仍会尝试加载代理；它不是“强制离线/跳过探测”开关。镜像和构建所需资源仍须预先准备。
正常模式下宿主代理失败停止。自动化调用加 `--no-enter`，初始化完成后返回；无TTY时也不进入交互shell。

## 认证信息的持久性

`AFD_PROXY_SAVE_CRED=0` 时，新认证仅保留在当前Shell代理变量和Git的 `GIT_CONFIG_COUNT/KEY_n/VALUE_n` 环境配置中，不写入新的Git全局代理URL或凭据文件。重复source复用本脚本的runtime配置位置，保留调用者其他Git环境配置；失败时恢复快照。
该设置不清除之前已存在的凭据。默认保存模式仍可能写全局代理配置，分享日志前应脱敏。
创建容器仅将非秘密控制项保存到Docker配置，认证环境通过当次 `docker exec --env NAME` 传入；后续独立exec须显式传递所需环境。不要把含密码的URL、密码值或完整环境输出写进命令日志。

## 缓存与部署

create_container.sh部署完整Git仓库到所选工作目录的 `shell-utils/`，外层proxy.sh仅转发到仓库内实现；已有文件副本会先备份。
宿主机和容器的代理缓存路径必须位于已确认可见的挂载中。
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
