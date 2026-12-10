# Triton 大 wheel 下载中断与续传

## 症状与修复位置

`pip install -e .` 在解析 vLLM-Ascend 依赖时下载约323 MB的 `triton-ascend==3.6.0.post2`，进度未完成就报 `Wheel ... is invalid`，符合响应截断或文件损坏的表现。仅增加 pip 重试不保证保留上次下载进度。

固定 vLLM-Ascend commit `7dcdb690` 的 requirements 明确要求此版本。已核对 2026-12-03 的 shell-utils 构建脚本和本次修复前的脚本：两者都没有 wheel 预取逻辑。本次接入位置是 `afd_build_and_compile.sh` 的 vLLM-Ascend 阶段、editable 安装之前；不是只增加一个未被调用的下载函数。

## 正常恢复

在正在构建的容器内更新实际使用的仓库，再重跑原构建命令：

```bash
cd /home/s00988495_test/shell-utils
git pull --ff-only
AFD_HOME_NAME=s00988495_test bash scripts/afd_build_and_compile.sh
```

无需因为下载失败再加 `--force`。已经安装精确版本时跳过预取；否则自动：

1. 下载到 `AFD/.cache/wheels/<完整文件名>.part`，中断保留已收到的字节。
2. 下一次请求使用 curl 的 `--continue-at -` 发送 Range，从文件末尾继续。
3. 对比322883964字节，验证 ZIP 全部条目的 CRC，以及 METADATA 包名/版本。
4. 校验通过后改名为完整 `.whl`，执行 `python3 -m pip install --no-index --no-deps <文件>`。
5. 确认安装版本后再运行 vLLM-Ascend 的 editable 安装；下载失败不会进入该安装或写入新的成功 stamp。

缓存位于源码 checkout 外，构建的 `--force` 不会删除此缓存。已有完整缓存会先校验再复用；同样大小的坏文件不会被当作成功。

## 只预取 wheel，手动解除阻塞

```bash
WHEEL='triton_ascend-3.6.0.post2-cp311-cp311-manylinux_2_27_aarch64.manylinux_2_28_aarch64.whl'
URL="https://mirrors.huaweicloud.com/ascend/repos/pypi/triton-ascend/$WHEEL"
OUT="/home/s00988495_test/AFD/.cache/wheels/$WHEEL"

bash scripts/fetch_whl.sh "$URL" "$OUT" 322883964 &&
  python3 -m pip install --no-index --no-deps "$OUT"

python3 -m pip show triton-ascend
```

输出文件必须保留完整的 Python/ABI/平台标签；不要保存为 `triton_ascend-3.6.0.post2.whl` 再交给 pip。该缩短名称不符合 wheel 文件名格式。

`fetch_whl.sh` 只负责下载和校验，不安装包。最终文件不存在时不要对 `.part` 执行 pip；命令失败后重跑同一条下载命令即可续传。坏 ZIP、校验不匹配文件或不被服务器接受的断点文件，会隔离为 `.bad.*` 后重新下载。

## 配置

| 变量 | 默认 / 含义 |
| --- | --- |
| `AFD_WHEEL_CACHE` | `$AFD_ROOT/.cache/wheels`；只影响构建预取，可指定其他持久目录 |
| `TRITON_ASCEND_WHEEL_URL` | 华为云3.6.0.post2的 CPython3.11/aarch64 wheel；可改内网镜像 |
| `TRITON_ASCEND_WHEEL_SIZE` | `322883964`；换其他 Python/架构 wheel 时须同步设置真实大小 |
| `TRITON_ASCEND_WHEEL_SHA256` | 可选可信 SHA256，构建传给下载器校验 |
| `AFD_WHL_MAX_ATTEMPTS` | `20`，每次启动的最大尝试次数 |
| `AFD_WHL_RETRY_DELAY` | `3`秒，尝试间隔 |
| `AFD_WHL_MAX_TIME` | `300`秒，每次 curl 的传输时间上限；超时后保留断点 |
| `PROXY_INSECURE_SSL` | 沿用本环境默认 `1`，curl 关闭证书验证；设 `0` 启用验证 |

默认二进制只匹配 Linux CPython3.11/aarch64。其他环境先指定相同3.6.0.post2版本、匹配 Python/ABI/平台的完整 wheel URL 和真实大小；pip 仍会检查其平台兼容性。

下载器需要 Bash、curl、Python 3。不要并发写入同一个输出文件；它不会更换当前 torch 栈，也不会清理 pip 的其他缓存。

## 回归验证

```bash
python3 -m unittest discover -s tests -p 'test_fetch_wheel.py' -v
```

测试使用本地 HTTP 服务和小 wheel，模拟截断、超时、重跑续传、Range 不支持、坏缓存和校验失败；并执行实际构建阶段的 Shell 代码，使用模拟 pip 确认本地预装在 editable 安装之前，失败不会调用后者或写成功 stamp。不下载真实323 MB包，也不执行 NPU 编译。

参考：[固定版本的 requirements](https://github.com/vllm-project/vllm-ascend/blob/7dcdb690caf879a17ab07382880d5773f5202e20/requirements.txt)、[华为云 wheel 索引](https://mirrors.huaweicloud.com/ascend/repos/pypi/triton-ascend/)。
