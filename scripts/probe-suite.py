"""Runs the whole suite in a terminal of its own, so every line has a true time, and says what the Mac was doing."""
import glob, os, pty, re, subprocess, sys, threading, time

os.makedirs("probe", exist_ok=True)
bundle = glob.glob(".build/debug/*PackageTests.xctest")[0]

def out(*command, timeout=60):
    try: return subprocess.run(command, capture_output=True, text=True, timeout=timeout).stdout
    except Exception as error: return f"{command}: {error}\n"

def run(number):
    state = {"test": "", "since": time.time(), "index": 0, "stuck": 0, "done": False}
    began = time.time()
    pid, terminal = pty.fork()
    if pid == 0:
        os.execvp("xcrun", ["xcrun", "xctest", bundle])

    def watch():
        with open(f"probe/machine-{number}.tsv", "w") as f:
            f.write("age\tindex\twebcontent\twebcontent_mb\tgpu_mb\tnetwork\ttests_mb\tall\tfree_mb\tcompressed_mb\tswap\tpressure\ttest\n")
            while not state["done"]:
                rows = [l.split(None, 3) for l in out("ps", "-axo", "pid=,rss=,%cpu=,comm=").splitlines()]
                rows = [r for r in rows if len(r) == 4]
                mb = lambda word: sum(int(r[1]) for r in rows if word in r[3]) // 1024
                pages = {m[1]: int(m[2]) * 16384 // 1048576 for m in re.finditer(r"(Pages [\w ]+):\s+(\d+)", out("vm_stat"))}
                f.write("\t".join(map(str, [round(time.time() - began), state["index"],
                    sum("WebKit.WebContent" in r[3] for r in rows), mb("WebKit.WebContent"), mb("WebKit.GPU"),
                    sum("WebKit.Networking" in r[3] for r in rows), mb("xctest"), len(rows), pages.get("Pages free"),
                    pages.get("Pages occupied by compressor"), out("sysctl", "-n", "vm.swapusage").strip(),
                    out("sysctl", "-n", "kern.memorystatus_vm_pressure_level").strip(), state["test"]])) + "\n")
                f.flush()
                age = time.time() - state["since"]
                if state["test"] and age > 10 and state["stuck"] != state["index"]:
                    state["stuck"] = state["index"]
                    name = f"probe/stuck-{number}-{state['index']}"
                    busiest = sorted(rows, key=lambda r: -float(r[2]))[:12]
                    with open(name + ".txt", "w") as s:
                        s.write(f"{state['test']} for {age:.1f} s\n" + "\n".join(" ".join(r) for r in busiest) + "\n")
                        tests = [r[0] for r in rows if r[3].endswith("xctest")]
                        web = sorted((int(r[0]) for r in rows if "WebKit.WebContent" in r[3]))[-2:]
                        for process in tests + [str(p) for p in web] + [r[0] for r in rows if "WebKit.GPU" in r[3]][-1:]:
                            s.write(f"\n##### {process}\n" + out("sudo", "sample", process, "1", "-mayDie")[:60000])
                time.sleep(2)
    watcher = threading.Thread(target=watch, daemon=True); watcher.start()
    slow, pending = [], b""
    with open(f"probe/suite-{number}.txt", "w") as f:
        while True:
            try: data = os.read(terminal, 65536)
            except OSError: break
            if not data: break
            pending += data
            *lines, pending = pending.split(b"\n")
            for raw in lines:
                line = raw.decode(errors="replace").rstrip()
                f.write(f"{time.time() - began:.2f} {line[:400]}\n"); f.flush()
                if m := re.search(r"Test Case '-\[\w+\.(.+)\]' started", line):
                    state.update(test=m[1], since=time.time(), index=state["index"] + 1)
                elif m := re.search(r"Test Case '-\[\w+\.(.+)\]' \w+ \(([\d.]+)", line):
                    if float(m[2]) > 18: slow.append((state["index"], m[1], float(m[2]), time.time()))
                    state["test"] = ""
    state["done"] = True; watcher.join(20); os.waitpid(pid, 0)
    print(f"suite {number}: {time.time() - began:.0f} s, stalls {slow}", flush=True)
    for index, _, seconds, end in slow[:2]:
        stamp = lambda t: time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t))
        log = out("log", "show", "--start", stamp(end - seconds - 3), "--end", stamp(end + 1), "--info", "--style", "compact", timeout=300)
        path = f"probe/log-{number}-{index}.txt"
        open(path, "w").write(log); subprocess.run(["gzip", path])

for number in range(1, int(sys.argv[1]) + 1): run(number)
