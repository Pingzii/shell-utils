"""host-UVA 自检：验证「设备核能否直接读注册过的宿主内存」（Engram host-offload 的前提）。

用法（容器内，任选一张空卡）：
    ASCEND_RT_VISIBLE_DEVICES=7 python3 check_host_uva.py

判读：
    RESULT ... OK match=True   → 这台机器能开 engram
    RESULT ... FAIL ... 507035 → 平台缺陷（ACL_ERROR_RT_VECTOR_CORE_EXCEPTION），engram 必然崩在第一个真实请求
    register rc=107002         → NPU context 没起来（先建个 tensor 再跑）
    register rc=107000         → 宿主内存注册失败，检查 /dev/shm 是否被 2 G 限制
"""
import ctypes
import sys

import torch
import torch_npu
from vllm.triton_utils import tl, triton

torch.zeros(8, dtype=torch.float16, device="npu:0")
torch.npu.synchronize()

acl = ctypes.CDLL("libascendcl.so")
acl.aclrtHostRegister.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32]
acl.aclrtHostRegister.restype = ctypes.c_int
acl.aclrtHostRegisterV2.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint64]
acl.aclrtHostRegisterV2.restype = ctypes.c_int
acl.aclrtHostGetDevicePointer.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p), ctypes.c_uint64]
acl.aclrtHostGetDevicePointer.restype = ctypes.c_int
acl.aclrtHostUnregister.argtypes = [ctypes.c_void_p]
acl.aclrtHostUnregister.restype = ctypes.c_int

SIZE = 1 << 20
PAT = lambda i: (i * 7 + 3) % 251


@triton.jit
def _read_kernel(ptrs, out, WIDTH: tl.constexpr):
    p = tl.load(ptrs).to(tl.pointer_type(tl.int8))
    tl.store(out + tl.arange(0, WIDTH), tl.load(p + tl.arange(0, WIDTH)).to(tl.float32))


def probe(uva, label):
    out = torch.zeros(256, dtype=torch.float32, device="npu:0")
    ptrs = torch.tensor([uva], dtype=torch.int64, device="npu:0")
    try:
        _read_kernel[(1,)](ptrs, out, WIDTH=256)
        torch.npu.synchronize()
        got = out[:4].cpu().tolist()
        exp = [PAT(i) for i in range(4)]
        print(f"RESULT {label}: OK got={got} match={got == exp}")
        return got == exp
    except Exception as e:  # noqa: BLE001
        print(f"RESULT {label}: FAIL {type(e).__name__} {str(e)[:160]}")
        return False


def main():
    from multiprocessing import shared_memory

    shm = shared_memory.SharedMemory(create=True, size=SIZE)
    mv = memoryview(shm.buf)
    for i in range(256):
        mv[i] = PAT(i)
    host = ctypes.addressof(ctypes.c_char.from_buffer(shm.buf))

    rc = acl.aclrtHostRegisterV2(ctypes.c_void_p(host), SIZE, 0x2)  # ACL_HOST_REG_MAPPED
    dp = ctypes.c_void_p()
    rc2 = acl.aclrtHostGetDevicePointer(ctypes.c_void_p(host), ctypes.byref(dp), 0)
    print(f"register rc={rc} getdevptr rc={rc2} host=0x{host:x} dev=0x{dp.value or 0:x}")
    ok = False
    if rc == 0 and dp.value:
        ok = probe(dp.value, "v2_mapped_devptr")
        acl.aclrtHostUnregister(ctypes.c_void_p(host))
    mv.release()
    try:
        shm.close()
        shm.unlink()
    except Exception:
        pass
    print("HOST_UVA_OK" if ok else "HOST_UVA_BROKEN")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
