"""The NanoVNA-H's firmware on the bench (docs/h-firmware.md, section 8): back up its whole flash,
install one image, check what answers, put a backup back. Each step on its own, run by hand with
the analyser's owner there; nothing here runs another step by itself.

    python3 firmware/tools/h_bench.py devices
    python3 firmware/tools/h_bench.py backup NAME          (in DFU: two reads, compared)
    python3 firmware/tools/h_bench.py install IMAGE.bin    (in DFU: our image, checked first)
    python3 firmware/tools/h_bench.py check                (running: who answers, and how)
    python3 firmware/tools/h_bench.py restore BACKUP.bin   (in DFU: a whole-flash backup back)

DFU: ST's loader in ROM, 0483:df11. Its way in is the firmware's (DiSlord's CONFIG > DFU, ours
`reset dfu` or the jog switch held at power-on); this H has no BOOT0 button outside the case.
dfu-util erases only the pages it writes, and nothing here writes the option bytes.
"""
import hashlib
import os
import struct
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, ROOT)
BACKUPS = os.path.join(ROOT, "build", "h-firmware")
FLASH = 128 * 1024
IMAGE_MAX = 96 * 1024  # ld/nanovna-h.ld


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def dfu_present():
    out = subprocess.run(["dfu-util", "-l"], capture_output=True, text=True).stdout
    return "[0483:df11]" in out


def need_dfu():
    if not dfu_present():
        sys.exit("no DFU device (0483:df11): put the H in DFU mode first")


def devices():
    print("DFU loader (0483:df11):", "present" if dfu_present() else "not present")
    import vna
    for port, model in vna.find_ports():
        print(f"{port}: {model}")


def backup(name):
    need_dfu()
    os.makedirs(BACKUPS, exist_ok=True)
    paths = [os.path.join(BACKUPS, f"{name}-read{i}.bin") for i in (1, 2)]
    for p in paths:
        if os.path.exists(p):
            sys.exit(f"{p} exists: choose another name")
    for p in paths:
        r = subprocess.run(["dfu-util", "-a", "0", "-s", f"0x08000000:{FLASH}", "-U", p], capture_output=True, text=True)
        if r.returncode != 0 or os.path.getsize(p) != FLASH:
            sys.exit(f"the read failed:\n{r.stdout}{r.stderr}")
    a, b = (sha(p) for p in paths)
    if a != b:
        sys.exit(f"the two reads differ ({a[:12]} and {b[:12]}): read again before writing anything")
    print(f"backed up: {paths[0]} (sha256 {a}), read twice, the same")


def check_image(path):
    data = open(path, "rb").read()
    sp, reset = struct.unpack_from("<II", data)
    problems = []
    if not 1024 <= len(data) < IMAGE_MAX:
        problems.append(f"{len(data)} bytes: an H image is under {IMAGE_MAX}")
    if not 0x20000000 <= sp <= 0x20004000:
        problems.append(f"stack pointer {sp:#010x} isn't in the H's 16 KB of RAM")
    if not reset & 1 or not 0x08000000 <= reset & ~1 < 0x08000000 + len(data):
        problems.append(f"reset vector {reset:#010x} isn't inside the image")
    elf = os.path.join(os.path.dirname(path), "firmware.elf")
    if os.path.exists(elf):
        r = subprocess.run([sys.executable, os.path.join(ROOT, "firmware", "tools", "check_image.py"), "--board", "h", path, elf,
                            next(iter(sorted(glob_nm())), "arm-none-eabi-nm")], capture_output=True, text=True)
        if r.returncode != 0:
            problems.append(r.stderr.strip())
    else:
        problems.append("no firmware.elf beside it: the image's ways back to DFU can't be checked")
    return problems


def glob_nm():
    import glob
    return glob.glob(os.path.expanduser("~/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin/arm-none-eabi-nm"))


def install(path):
    problems = check_image(path)
    if problems:
        sys.exit("not installed:\n  " + "\n  ".join(problems))
    need_dfu()
    print(f"installing {path} ({os.path.getsize(path)} bytes, sha256 {sha(path)[:16]}...)")
    r = subprocess.run(["dfu-util", "-a", "0", "-s", "0x08000000:leave", "-D", path], capture_output=True, text=True)
    print(r.stdout[-600:])
    if r.returncode != 0 and "Error during download get_status" not in r.stdout + r.stderr:
        # dfu-util reports the loader leaving for the image as an error on some versions.
        sys.exit(f"dfu-util failed:\n{r.stderr}")
    print("written; the H starts it now")


def restore(path):
    size = os.path.getsize(path)
    if size != FLASH:
        sys.exit(f"{path} is {size} bytes: a whole-flash backup is {FLASH}")
    need_dfu()
    print(f"putting back {path} (sha256 {sha(path)[:16]}...)")
    r = subprocess.run(["dfu-util", "-a", "0", "-s", "0x08000000:leave", "-D", path], capture_output=True, text=True)
    print(r.stdout[-600:])
    if r.returncode != 0 and "Error during download get_status" not in r.stdout + r.stderr:
        sys.exit(f"dfu-util failed:\n{r.stderr}")
    print("written; the H starts it now")


def check():
    import vna
    ports = [p for p, m in vna.find_ports() if m == vna.MODEL_H]
    if not ports:
        sys.exit("no NanoVNA-H on USB")
    with vna.NanoVNA(ports[0]) as v:
        print(f"{ports[0]}: {v.identity['model']} {v.identity['firmware']} (raw family {v.raw_family})")
        for line in v.command("info"):
            print("  " + line)
        print(f"  battery {v.battery_volts():.2f} V")
        if v.open_h and "scan" not in " ".join(v.command("help")):
            print("  (image 1: no scans)")
            return
        t = time.monotonic()
        s = v.sweep(100e6, 900e6, 101, raw=True)
        print(f"  a raw scan of 101 points, 100-900 MHz, in {time.monotonic() - t:.2f} s: |S11| "
              f"{min(abs(g) for g in s.s11):.4f} to {max(abs(g) for g in s.s11):.4f}, |S21| "
              f"{min(abs(g) for g in s.s21):.4f} to {max(abs(g) for g in s.s21):.4f}")


if __name__ == "__main__":
    commands = {"devices": devices, "backup": backup, "install": install, "check": check, "restore": restore}
    if len(sys.argv) < 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]](*sys.argv[2:])
