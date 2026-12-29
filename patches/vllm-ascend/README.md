# vLLM-Ascend compatibility backports

This directory preserves the **historical 0.34 backport** for base
`7dcdb690caf879a17ab07382880d5773f5202e20`; it is not the current build target.
The default build now targets `86f638ed289d480cac305f2a94b1fdbfbe74f3b5`,
which already contains the upstream fix, and no longer invokes this backport.
Do not change the old manifest's base/hash to make it appear applicable to 0.36.
`manifest.json` pins the production-file hunks from upstream commit
[`2b4c8960cea4e68f7b021f4e2707d100e52e9ee7`](https://github.com/vllm-project/vllm-ascend/commit/2b4c8960cea4e68f7b021f4e2707d100e52e9ee7),
“Size DSA SAS metadata plans from device cores”, by LXX1122.
The upstream files are Apache-2.0 licensed; their original headers remain intact.

The patch sizes the SAS plan buffer from device core counts instead of assuming
2048 entries. The helper validates the base revision and patch checksum, checks
application first, never resets existing changes, and recognizes an already
applied patch or a source revision that contains the upstream fix.

This is the upstream device-core sizing fix, not a copy of the separate on-device
17-addition/7-deletion workaround described in the real-run report. Local checks
cover clean application and Python sizing logic. A fresh device startup remains
necessary to validate this backport with the target CANN/operator build.
