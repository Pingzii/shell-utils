# Triton 大 wheel 下载中断与续传

## 当前 0.36 构建目标

当前固定 Ascend `86f638ed` 要求 **`triton-ascend===3.6.0+dev20261215`**。
`3.6.0.post2` 属于旧 0.34 栈，不能替代这个 dev 版本。
精确配套及环境边界见 [当前构建目标](afd_build_target.md)。

构建先检查已安装版本；匹配则不下载。不匹配时必须提供可信的完整 wheel URL 和真实字节数，
脚本没有内置猜测的 dev wheel 地址/大小，也不沿用旧 CPython3.11 的 323 MB 默认包。
续传/校验仍在 vLLM-Ascend editable 安装之前执行；下载或校验失败不会写成功 stamp。

## 正常恢复

在正在构建的容器内更新实际使用的仓库，再重跑原构建命令：

```bash
cd /home/s00988495_test/shell-utils
git pull --ff-only
AFD_HOME_NAME=s00988495_test bash scripts/afd_build_and_compile.sh
```

执行前先核对匹配的 0.36 容器依赖；缺少精确 Triton 时先设置
`TRITON_ASCEND_WHEEL_URL` 和 `TRITON_ASCEND_WHEEL_SIZE`，可选可信 SHA256。
无需因为下载失败再加 `--force`。已有精确版本跳过预取；否则自动：

1. 下载到 `AFD/.cache/wheels/<完整文件名>.part`，中断保留已收到的字节。
2. 下一次请求使用 curl 的 `--continue-at -` 发送 Range，从文件末尾继续。
3. 对比提供的真实字节数，验证 ZIP 全部条目的 CRC，以及 METADATA 包名/版本。
4. 校验通过后改名为完整 `.whl`，执行 `python3 -m pip install --no-index --no-deps <文件>`。
5. 确认安装版本后再运行 vLLM-Ascend 的 editable 安装；下载失败不会进入该安装或写入新的成功 stamp。

缓存位于源码 checkout 外，构建的 `--force` 不会删除此缓存。已有完整缓存会先校验再复用；同样大小的坏文件不会被当作成功。

## 历史 0.34 wheel 的独立下载示例

下面的具体文件和大小来自旧 Ascend `7dcdb690` 的下载故障复现，**不是当前 0.36 构建依赖**。
`fetch_whl.sh` 是通用下载器，因此保留这个已记录的历史例子；当前 dev wheel 应使用其真实
文件名、源和大小，不能只替换下方版本字符串就猜测地址/字节数。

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
| `TRITON_ASCEND_WHEEL_URL` | 无默认；未安装精确 dev 版本时填写可信、匹配 Python/ABI/平台的完整 wheel URL |
| `TRITON_ASCEND_WHEEL_SIZE` | 无默认；上述 wheel 的真实正整数大小，不能沿用旧包字节数 |
| `TRITON_ASCEND_WHEEL_SHA256` | 可选可信 SHA256，构建传给下载器校验 |
| `AFD_WHL_MAX_ATTEMPTS` | `20`，每次启动的最大尝试次数 |
| `AFD_WHL_RETRY_DELAY` | `3`秒，尝试间隔 |
| `AFD_WHL_MAX_TIME` | `300`秒，每次 curl 的传输时间上限；超时后保留断点 |
| `PROXY_INSECURE_SSL` | 沿用本环境默认 `1`，curl 关闭证书验证；设 `0` 启用验证 |

当前构建只接受完整的 `triton_ascend-3.6.0+dev20261215-*.whl` 名称，支持 URL 中编码的 `+`。
pip 仍检查真实 Python/ABI/平台兼容性，脚本不会把错误平台的 wheel 重新命名为可用包。

下载器需要 Bash、curl、Python 3。不要并发写入同一个输出文件；它不会更换当前 torch 栈，也不会清理 pip 的其他缓存。

## 回归验证

```bash
python3 -m unittest discover -s tests -p 'test_fetch_wheel.py' -v
```

测试使用本地 HTTP 服务和小 dev 版本 wheel，模拟截断、超时、重跑续传、Range 不支持、坏缓存和校验失败；并执行实际构建阶段的 Shell 代码，使用模拟 pip 确认缺少 URL/大小时停止、本地预装先于 editable 安装、精确版本复用及编码文件名处理。不下载真实大包，不安装当前 Python 环境，也不执行 NPU 编译。

参考：[当前固定版本 requirements](https://github.com/vllm-project/vllm-ascend/blob/86f638ed289d480cac305f2a94b1fdbfbe74f3b5/requirements.txt)、[历史 0.34 requirements](https://github.com/vllm-project/vllm-ascend/blob/7dcdb690caf879a17ab07382880d5773f5202e20/requirements.txt)。
