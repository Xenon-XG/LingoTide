#!/usr/bin/env python3
"""Run a local test child with IP socket creation blocked (Linux x86-64)."""
import ctypes as c, errno, platform, resource, socket, subprocess, sys
if platform.system()!="Linux" or platform.machine()!="x86_64" or len(sys.argv)<2:
    sys.exit("Use Linux x86_64 with libseccomp.so.2 and provide the test command")
def no_ip():
    lib=c.CDLL("libseccomp.so.2")
    lib.seccomp_init.restype=c.c_void_p
    ctx=c.c_void_p(lib.seccomp_init(0x7fff0000))
    lib.seccomp_syscall_resolve_name.argtypes=[c.c_char_p]
    lib.seccomp_syscall_resolve_name.restype=c.c_int
    lib.seccomp_load.argtypes=[c.c_void_p]
    lib.seccomp_release.argtypes=[c.c_void_p]
    lib.seccomp_release.restype=None
    if not ctx: raise RuntimeError("seccomp_init")
    class Cond(c.Structure):
        _fields_=[("arg",c.c_uint),("op",c.c_int),("a",c.c_uint64),("b",c.c_uint64)]
    lib.seccomp_rule_add_array.argtypes=[c.c_void_p,c.c_uint32,c.c_int,c.c_uint,c.POINTER(Cond)]
    sc=lib.seccomp_syscall_resolve_name(b"socket")
    for family in (socket.AF_INET,socket.AF_INET6):
        rule=Cond(0,4,family,0)
        if lib.seccomp_rule_add_array(ctx,0x00050000|errno.EPERM,sc,1,c.byref(rule))!=0:
            raise RuntimeError("rule")
    if lib.seccomp_load(ctx)!=0: raise RuntimeError("load")
    lib.seccomp_release(ctx)
    for family in (socket.AF_INET,socket.AF_INET6):
        try: socket.socket(family)
        except PermissionError: continue
        raise RuntimeError("IP socket unexpectedly allowed")
print("Linux child test: block IPv4 + IPv6 socket creation; verify EPERM before exec",flush=True)
result=subprocess.run(sys.argv[1:],preexec_fn=no_ip,close_fds=True)
usage=resource.getrusage(resource.RUSAGE_CHILDREN)
print("exit",result.returncode,"peakRSSKiB",usage.ru_maxrss,"userSeconds",round(usage.ru_utime,3),"systemSeconds",round(usage.ru_stime,3))
sys.exit(result.returncode)
