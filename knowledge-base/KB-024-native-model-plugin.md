# KB-024 · 原生混部漏掉Ascend模型注册插件

| 字段 | 内容 |
| --- | --- |
| 阶段 | P3/P6/P7 |
| 状态 | confirmed |
| 最近核对 | 2026-12-12 |
| 适用范围 | vLLM 62d4bc3c、vLLM-Ascend 7dcdb690；显式设置VLLM_PLUGINS的原生混部启动器 |

## 现象与原因

设备为NPU且Ascend平台已加载，模型仍报`DeepseekV4 attention requires a CUDA device`，路径落在上游NVIDIA实现。先核对模型注册，不据此认定设备或模型权重错误。

vLLM的插件加载器按entry-point名称过滤平台与通用插件。仅设置`VLLM_PLUGINS=ascend`会选择平台，却排除通用插件`ascend_model`，相应原生模型注册没有执行。
依据为固定版本的[vLLM加载器](https://github.com/vllm-project/vllm/blob/62d4bc3c7e33b1b6c906e233e6af2d3506c482ca/vllm/plugins/__init__.py)及[Ascend entry points](https://github.com/vllm-project/vllm-ascend/blob/7dcdb690caf879a17ab07382880d5773f5202e20/setup.py)。后续版本应重新核对实际安装元数据和解析到的模型类。

## 处理与复验

原生混部启动器包含`ascend,ascend_model,ascend_kv_connector,ascend_service_profiling`。矩阵身份检查按集合校验平台/模型注册及原生可选entry points，拒绝`afd`和其他未声明插件；不要求插件顺序一致，也不接受错误的名称空格。
不要连带改变已验证的AFD插件配置。允许profiling注册插件不表示正式性能期间开启采集，仍需检查profiler配置及状态。

保留首次错误；修复后用新服务身份检查实际模型类、生成、SSE、精度及性能配置。只有启动命令或allowlist存在，不能证明模型在设备上运行成功。

## 验证历史与来源

用户提供的2026-12-12设备报告称原生8卡经此修复后完成服务、GSM8K和三轮性能；蓝区核对了上述固定版本源码并验证启动参数与身份拒绝逻辑，未重新执行NPU测试。
绿区报告将此问题临时编号为KB-023；主仓KB-023已用于ss缺失，本条统一登记为KB-024，避免覆盖旧条目。原始设备产物未随报告传入蓝区，设备结论保留来源归属。
