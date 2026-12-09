# DeepSeek-V4.1 AFD 交接给刘清源（#693 → #697）

日期：2026-12-04
交接人：宋元盟
接收人：刘清源

## 1. 当前边界

- **#693**：只交付 **同步 CAMP2P + gate-on-FFN + quant_mode=0 + text-only** 的 V4.1 AFD 基础。
- **Async CAM**：已从 #693 删除，不再准入；旧实现仅保留在参考分支
  `feat/v41-async-cam @ 986703ca`，**不要求 #697 复用**。
- **#697**：在 #693 合入主干的公共 adapter 上接入 **Async Mega**，按 Mega 自己的
  shell、权重、state、PCP/DBO/replay 路径实现。

支持矩阵：

| 后端 | gate | 归属 |
|---|---|---|
| 同步 `CAMP2pAFDConnector` | FFN | #693 |
| Async CAM | Attention | 已拆出，参考分支，不在本线交付 |
| Async Mega | Attention | #697 |
| CAMP2P + gate-on-A | — | 明确拒绝 |

## 2. 代码位置与提交

- PR #693：`pr/534-v41`
- 最新 head：`f79caf8e`
- 关键提交：
  - `7a7d51aa`：删除 Async CAM 专用实现
  - `f79caf8e`：同步准入、权重策略和文档收口
- 参考分支：`feat/v41-async-cam`（`986703ca`，拆分前快照，只供参考）

主要文件：

```text
afd_plugin/model_executor/models/npu/deepseek_v41.py
afd_plugin/compat/npu/feature_validation.py
tests/unit/model_executor/models/npu/test_deepseek_v41.py
tests/unit/compat/npu/test_feature_validation.py
docs/design/module/model_integration.md
```

注册入口：`DeepseekV41ForCausalLM → AFDDeepseekV41ForCausalLM`。

## 3. #693 的同步路径

```text
Attention:
  native decoder / HC / Engram
  → 发送 hidden_states + input_ids
FFN:
  native DeepseekV41MoE（gate + shared + routed）
  → 通过 compute_ffn_output 消费 input_ids
  → 结果回传 Attention
```

关键约束（不要改掉）：

- `afd_requires_input_ids = True`：V4.1 Hash routing 需要 token IDs；
- FFN 侧 `compute_ffn_output()` 从 forward context 读取 IDs；
- FFN 始终拥有 native gate/shared/routed；
- Attention 的 FFN slot 是参数无关的远端传输路径；
- native decoder bounded replay **关闭**（`--no-swa-bounded-replay`）：
  #693 当前同步实现未适配 bounded replay，因此关闭；这不代表其他路径也不能适配，
  若 #697 需要开启，先双方核对再决定由哪个 PR 承载。
- 权重策略：
  - Attention：attention、启用的 Engram；
  - FFN：gate、`bias_vl`、shared、routed experts；
  - HC/norm、顶层公共权重：两角色共享。

已删除、不要重新加回同步路径：

- `get_quantized_expert_weights()`；
- `_extract_quantized_expert_weights`；
- gate-on-A 的 W8A8 `w13_weight_scale_fp32` 后处理；
- `get_experts_routing_spec()`；
- gate-on-A 的 MoE/shared 构造分支。

### 3.1 Engram 只在 Attention 角色

V4.1 的 Engram 注入发生在 decoder layer **输入侧**：native 先做
`layer.engram(...)` 加法，再调用 `layer(...)` 进入 attention→MoE。因此：

- 4A4F 下，层的起始阶段在 Attention，Engram 表由 Attention 拥有；
- Attention 把 hidden states 传给 FFN 时，Engram 已经注入完成；
- FFN 只消费已注入的 hidden，构造 `has_engram=False`，**不加载表、不传
  `--engram-config`**；
- 实测 offload 记录为 A=8（2 个 Engram 层 × 4 DP rank）、F=0，三轮
  （精度 eager/graph、性能 graph）一致。

给 F 加 `--engram-config` 只会让它重复注册整张表（约 94.42 GiB host/层），
不会改变数值。只有改变并行布局，让 Engram 层起始阶段落到 F，或启用
`shared_engram`（RDMA 远端表）时，才需要重新评估 F 的配置。

## 4. #697 需要补的 Mega 增量

建议优先在 #693 的 `AFDDeepseekV41DecoderLayer` / `AFDDeepseekV41Model` 上增加
connector 分支；是否合并已有文件或另起模块，由合并后的职责和双方核对结果决定。

### 4.1 Attention shell

- Mega Attention shell：保留有效行裁剪、零有效行仍参与通信、返回后恢复物理行数；
- `bias_vl` 构造与权重归属：Mega Attention 拥有它，FFN 主动不构造；
- 不要让 Mega shell 覆盖同步 CAMP2P 的远端传输路径。

### 4.2 执行器接口

- `get_mega_expert_weights(rank)`；
- model state、PCP/DBO/replay 状态；
- Mega 专属的 ubatch / 有效行处理；
- 保留 #633 的 `AFDModelHooks` / `AFDCausalLMHooks`；
- 同步路径继续用 `compute_ffn_output()`，不替换。

### 4.3 准入

- Mega 专属准入放在 `feature_validation.py` / adapter 的 connector 分支；
- 不要删除或放宽同步 CAMP2P 的拒绝条件；
- 错误信息描述稳定支持条件，不要把临时 PR 编号写进生产报错。

### 4.4 权重与测试

- 复用 `_weight_utils.layer_weight_path` / `filter_role_weights`；
- Mega 的 `bias_vl` 规则单独加参数，构造和过滤同时改，不能只改过滤；
- 增加 Mega 构造、权重归属、PCP/DBO/有效行测试；
- 合并重复的 model adapter / weights 实现，保留 Mega 特有行为；最终是否删除某个文件，
  由合并后的职责划分决定。

## 5. 无需直接复用的旧 Async CAM 实现

旧 Async CAM 的以下实现**不要求** Mega 直接复用，但也不禁止复用其中适用的代码：

- `get_quantized_expert_weights()` / W4A8/W8A8 extractor；
- gate-on-A 的 Attention shell / shared experts 分支；
- Async CAM 专用测试。

这些只作为参考分支存在；Mega 有自己不同的 shell、权重和 state 路径，具体取舍由
双方核对后决定。

## 6. 验证状态

### 6.1 归属 `6c9adc29`（拆分前全量数据）

A5 4A4F、Engram on、graph `FULL_DECODE_ONLY`：

- GSM8K 全量 1319：eager **95.75**，graph **95.60**，差 −0.15pp；
- 标准性能 128×8222/32：total **375,661 tok/s**，output **1,456 tok/s**，
  E2EL **2375.9 ms**，0 failed；
- 启动：热缓存 eager ~14.8 min，graph ~17.9 min。

### 6.2 当前 head `f79caf8e`

- CPU：168 passed / 2 skipped，ruff/mypy 通过；
- CI：DCO + pre-commit 绿；
- A5 短回归已通过（clean tree）：
  - chat `max_tokens=600`：eager 内容 103 字符、13.48 s；graph 内容完全一致、1.21 s；
  - ACL graph replay：A=4（4 DP rank），F=0；
  - Engram offload：A=8（2 层 × 4 DP rank），F=0；
  - 无 missing input_ids、KeyError 或通信错误。

运行注意：

- F/A 要间隔约 8 秒背靠背启动，不要等 F ready 再起 A；AFD connector 有
  1801 s client 等待超时；
- V4.1 是 reasoning 模型，判“生成非空”要用 `/v1/chat/completions` 且
  `max_tokens>=600`；`max_tokens=128` 的 `/v1/completions` 可能返回空 text
  但 HTTP 仍 200。

新 HEAD 的回归证据归 `f79caf8e`；全量精度/性能仍归 `6c9adc29`，不要改称
新 HEAD 实测。

## 7. 建议合入与接入顺序（待双方确认）

1. 建议 #693 先合入 main（同步基础）；
2. #694 MiniMax 可独立 rebase 后合入，不依赖 #693；
3. #697 rebase 到 main 后：
   - 合并重复 adapter/weights 实现，保留 Mega 特有行为；
   - 在 #693 的公共 adapter 上加 Mega 分支；
   - 保留自己的 state/ubatch/Mega 权重/PCP 校验/recipe；
4. A5 Mega 验证仍归 #697 自己的提交。

以上顺序只是建议，最终以双方确认为准。

## 8. 开放问题

- 原生 V4.1 Attention 构造与 #693 的本地构造存在差异（#693 当前仍是复制 native
  初始化，不是 `super().__init__`）。若 #697 接入需要调整公共构造，双方先核对差异，
  再确定由哪个 PR 承载；合入前优先识别这些差异，避免后续返工。
- 数值 parity、长稳定性、eager 性能尚未覆盖。
- Async CAM 是否以后单独做，取决于产品优先级；当前不在 #693/#697 的交付范围。
