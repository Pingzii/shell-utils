# vLLM-Ascend compatibility backports

The default base remains `7dcdb690caf879a17ab07382880d5773f5202e20`.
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
