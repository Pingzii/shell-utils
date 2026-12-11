# KB-002 · AISBench 性能配置缺少 pkg_resources

| 字段 | 内容 |
| --- | --- |
| 阶段 | P6 |
| 状态 | confirmed |
| 最近核对 | 2026-12-11 |
| 适用范围 | 使用MMEngine加载synthetic配置的AISBench版本；现场setuptools为84.2.1 |

## 现象与搜索词

`ModuleNotFoundError: No module named 'pkg_resources'`，外层可能包装为 `TMAN-CFG-001` / `invalid syntax` / `synthetic_gen.py` 配置加载失败。精度路径可运行，但性能第一轮失败。

## 诊断与原因

读内层traceback，确认调用方是MMEngine的包路径解析，而不是直接认定配置Python语法写错。核对实际评测环境中的 `ais_bench_benchmark`、`mmengine`、`setuptools` 版本；单纯 `pip show ais_bench_benchmark` 不足以证明配置可加载。

## 处理与复验

[aisbench_run.sh](../scripts/aisbench_run.sh)在改写配置前实际加载synthetic配置，缺依赖时给提示。若确认是旧MMEngine依赖已移除的接口，在已授权的专用评测环境使用兼容依赖组合；现场采用 `setuptools<81`。也可验证更新MMEngine的方案，不能不经检查就降级整个推理环境。
修复后重新验证实际配置加载和一轮perf，请求成功数、指标和退出码均需保留。runner只检测与提示，不自动安装兼容版本。

## 验证历史与来源

- 2026-12-11用户实跑反馈：专用容器安装 `setuptools<81` 后三轮perf完成，0失败；原始日志在设备侧。
- shell-utils `4568759`：前置检查及“失败前不改写配置”的本地测试通过，见[评测测试](../tests/test_gsm8k_benchmark.py)。
