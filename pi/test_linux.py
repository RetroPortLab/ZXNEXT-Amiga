#!/usr/bin/env python3
# Runs pi/build/anpiram (the NextPi build of pi/piram.c) in the Unicorn ARM
# emulator: the Linux system calls it makes are answered here, its GPIO block
# is a model, and a model of the FPGA side (next/pi_bridge.v's steps) writes
# and reads Pi memory through it.
#   pip install unicorn pyelftools; pi/build.sh; python3 pi/test_linux.py
import sys, struct, random
from elftools.elf.elffile import ELFFile
from unicorn import *
from unicorn.arm_const import *

ELF = sys.argv[1] if len(sys.argv) > 1 else __file__.rsplit('/', 1)[0] + '/build/anpiram.elf'
GPIO_VA = 0x40000000
STACK = 0x7F000000

mu = Uc(UC_ARCH_ARM, UC_MODE_ARM)
mu.ctl_set_cpu_model(UC_CPU_ARM_1176)
with open(ELF, 'rb') as f:
    e = ELFFile(f)
    entry = e.header.e_entry
    for seg in e.iter_segments():
        if seg['p_type'] != 'PT_LOAD': continue
        va, msz = seg['p_vaddr'], seg['p_memsz']
        base = va & ~0xFFF; size = ((va + msz + 0xFFF) & ~0xFFF) - base
        mu.mem_map(base, size)
        mu.mem_write(va, seg.data())
mu.mem_map(STACK - 0x100000, 0x100000)
mu.reg_write(UC_ARM_REG_SP, STACK - 16)
mu.mem_map(GPIO_VA, 0x1000)

# ---- GPIO model ----------------------------------------------------------
# as AlpineNext leaves them: SPI on GPIO 7-11, serial on 14/15, 25 driven high
fsel = [(1 << 21) | (1 << 24) | (4 << 27), 0x24024, 1 << 15]
latch = (1 << 7) | (1 << 8) | (1 << 25)
edges = 0
last_ready = 1
fpga_out, fpga_oe = 0, 0
log = []
clash = 0

def pi_outputs():
    m = 0
    for p in range(28):
        f = (fsel[p // 10] >> (3 * (p % 10))) & 7
        if f == 1 or (f == 4 and p in (10, 11)): m |= 1 << p
    return m

def levels():
    global clash
    pm = pi_outputs()
    if pm & fpga_oe: clash += 1
    l = (fpga_out & fpga_oe) | (latch & pm)
    l |= ~(pm | fpga_oe) & 0x1FF
    l |= 1 << 14            # serial TX idles high
    return l

# ---- FPGA model: a script of steps, advanced when the Pi acknowledges ----
AD = lambda d: (d & 0x3FFF) | ((d & 0xC000) << 12)
UNAD = lambda l: (l & 0x3FFF) | ((l >> 12) & 0xC000)
req = 0
mem = {}
ops = []
random.seed(1)
written = []
for i in range(300):
    if random.random() < 0.6 or not written:
        a = random.choice([random.randrange(0, 1 << 21), 0, (1 << 21) - 1] + ([written[-1]] if written else []))
        kind = random.choice([3, 3, 1, 2])
        ops.append(('w', a, kind, random.randrange(65536)))
        written.append(a)
    else:
        ops.append(('r', random.choice(written + [random.randrange(0, 1 << 21)]), 0, None))
ops += [('r', a, 0, None) for a in written]
# read streams: ('s', address, stream 1 or 2, words) gives the address to a
# stream and reads on from there; ('c', None, stream, words) reads on in a
# stream without a new address; the streams end before any other access
base = 0x40000
for i in range(40): ops.append(('w', base + i, 3, 0x5000 + i * 0x0101))
for i in range(40): ops.append(('w', 0x1FFFF0 + i & 0x1FFFFF, 3, 0x9000 + i))
ops += [('s', base, 1, 5), ('c', None, 1, 3), ('s', 0x1FFFF0, 2, 4), ('c', None, 1, 2), ('c', None, 2, 20), ('c', None, 1, 6),
        ('w', base + 20, 3, 0xABCD), ('s', base + 18, 2, 4), ('r', base + 20, 0, None), ('s', base + 30, 1, 1), ('c', None, 2, 1)]
nextp = {1: 0, 2: 0}
srem = 0
sid = 0
state = 'start'
op_i = 0
errors = 0
done = 0
cur = None

def fpga_step():
    """called on every GPIO read: act like pi_bridge.v"""
    global state, req, fpga_out, fpga_oe, op_i, cur, errors, done, edges, last_ready, sid, srem
    l = levels()
    ack = (l >> 24) & 1
    ready = (l >> 25) & 1
    if state == 'start':
        if ready and not last_ready: edges += 1
        last_ready = ready
        if ready and edges >= 8:
            req = ack
            state = 'idle'
        return
    if ack != req: return               # Pi still working on the step
    if state == 'idle':
        if op_i >= len(ops): state = 'end'; return
        cur = ops[op_i]; op_i += 1
        k, a, kind, d = cur
        if k == 'c': raise SystemExit('test script: a stream continues after the streams ended')
        cmd = kind if k == 'w' else 0
        fpga_out = AD(a & 0xFFFF) | ((a >> 16) << 16) | (cmd << 21)
        fpga_oe = (0x3FFF | (3 << 26)) | (0xFF << 16)
        req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
        state = 'addr'
    elif state == 'addr':
        k, a, kind, d = cur
        if k == 'w':
            fpga_out = (fpga_out & ~(0x3FFF | (3 << 26))) | AD(d)
            req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
            state = 'wdata'
        elif k == 's':
            fpga_oe &= ~(0x3FFF | (3 << 26))
            sid = kind; srem = d; nextp[sid] = a
            fpga_out = (fpga_out & ~(3 << 21)) | (sid << 21)
            req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
            state = 'sdata'
        else:
            fpga_oe &= ~(0x3FFF | (3 << 26))
            req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
            state = 'rdata'
    elif state == 'sdata':
        got = UNAD(l)
        want = mem.get(nextp[sid], 0)
        if got != want:
            errors += 1
            if errors < 5: print('stream %d read %06X: %04X, expected %04X' % (sid, nextp[sid] * 2, got, want))
        nextp[sid] = (nextp[sid] + 1) & 0x1FFFFFF     # 64 MB: on into the next page
        done += 1; srem -= 1
        if srem == 0 and op_i < len(ops) and ops[op_i][0] == 'c':
            _, _, sid, srem = ops[op_i]; op_i += 1
        if srem > 0:
            fpga_out = (fpga_out & ~(3 << 21)) | (sid << 21)
            req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
        else:
            fpga_out &= ~(3 << 21)                 # command 0: the streams end
            req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
            state = 'rrel'
    elif state == 'wdata':
        k, a, kind, d = cur
        old = mem.get(a, 0)
        mem[a] = d if kind == 3 else (old & 0xFF00) | (d & 0xFF) if kind == 1 else (old & 0xFF) | (d & 0xFF00)
        done += 1
        state = 'idle'
    elif state == 'rdata':
        k, a, kind, d = cur
        got = UNAD(l)
        if got != mem.get(a, 0):
            errors += 1
            if errors < 5: print('read %06X: %04X, expected %04X' % (a * 2, got, mem.get(a, 0)))
        done += 1
        req ^= 1; fpga_out = (fpga_out & ~(1 << 23)) | (req << 23)
        state = 'rrel'
    elif state == 'rrel':
        fpga_oe |= 0x3FFF | (3 << 26)
        state = 'idle'

reads = 0
def gpio_hook(uc, access, addr, size, value, data):
    global latch, reads
    off = addr - GPIO_VA
    if access == UC_MEM_WRITE:
        if off < 12: fsel[off // 4] = value
        elif off == 0x1C: latch |= value
        elif off == 0x28: latch &= ~value
        fpga_step()
    else:
        reads += 1
        fpga_step()
        v = levels() if off == 0x34 else fsel[off // 4] if off < 12 else 0
        uc.mem_write(addr, struct.pack('<I', v & 0xFFFFFFFF))
        if state == 'end': uc.emu_stop()
mu.hook_add(UC_HOOK_MEM_READ | UC_HOOK_MEM_WRITE, gpio_hook, begin=GPIO_VA, end=GPIO_VA + 0xFFF)

# ---- Linux system calls --------------------------------------------------
calls = []
def svc(uc, intno, data):
    if intno != 2: return
    n = uc.reg_read(UC_ARM_REG_R7)
    a = [uc.reg_read(r) for r in (UC_ARM_REG_R0, UC_ARM_REG_R1, UC_ARM_REG_R2, UC_ARM_REG_R3, UC_ARM_REG_R4, UC_ARM_REG_R5)]
    r = 0
    if n == 5:   # open
        path = bytes(uc.mem_read(a[0], 32)).split(b'\0')[0].decode()
        calls.append('open %s flags %o' % (path, a[1])); r = 3 if path == '/dev/gpiomem' else -2
    elif n == 192:   # mmap2
        calls.append('mmap2 len %d prot %d flags %d fd %d pgoff %d' % (a[1], a[2], a[3], a[4], a[5])); r = GPIO_VA
    elif n == 2: calls.append('fork'); r = 0          # be the child
    elif n == 66: calls.append('setsid')
    elif n == 97: calls.append('setpriority %d' % ((a[2] ^ 0x80000000) - 0x80000000))
    elif n == 4: calls.append('write %r' % bytes(uc.mem_read(a[1], a[2])))
    elif n == 248: calls.append('exit %d' % a[0]); uc.emu_stop()
    else: calls.append('syscall %d' % n); r = -38
    uc.reg_write(UC_ARM_REG_R0, r & 0xFFFFFFFF)
mu.hook_add(UC_HOOK_INTR, svc)

mu.emu_start(entry, 0, count=400_000_000)
for c in calls: print('  ' + c)
print('GPIO reads %d; %d accesses done of %d, %d wrong, pin clashes %d, serial pins %s' %
      (reads, done, len(ops), errors, clash, 'kept' if (fsel[1] >> 12) & 0x3F == 0x24 else 'CHANGED'))
ok = state == 'end' and errors == 0 and clash == 0 and (fsel[1] >> 12) & 0x3F == 0x24
print('PI LINUX PASS' if ok else 'PI LINUX FAIL')
sys.exit(0 if ok else 1)
