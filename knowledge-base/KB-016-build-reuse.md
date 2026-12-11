# KB-016 · stamp命中但安装身份或源码不一致

| 字段 | 内容 |
| --- | --- |
| 阶段 | P2 |
| 状态 | reference |
| 最近核对 | 2026-12-11 |
| 适用范围 | 复用源码/构建目录，新容器或已有dirty diff |

## 现象与搜索词

构建被stamp跳过，但import错误、包来自另一路径，或源码打补丁后仍使用旧产物。

## 诊断与原因

源码目录和stamp不证明当前Python环境已安装。核对当前容器身份、包版本/加载路径、源码HEAD/dirty diff、SOC、CANN/torch ABI与所需算子。新容器与旧容器即使共享目录也可能不是同一个安装环境。

## 处理与复验

当前stamp包含HEAD/SOC/受跟踪diff指纹，源码补丁会使旧缓存失效；它仍不是完整环境fingerprint。先确认实际差异，再在授权范围内重装/构建，不直接force删除已有源码。
任意版本与源码补丁改变后使用新run，记录实际加载路径和产物检查。未跟踪文件及外部依赖变化不由该diff指纹完整覆盖。

## 验证历史与来源

原排障索引及[构建脚本](../scripts/afd_build_and_compile.sh)。`4568759` 的[test_soc.py](../tests/test_soc.py)验证tracked diff变化导致重建；不证明完整安装环境已验证。
