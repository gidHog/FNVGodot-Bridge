"""Automated in-game test: starts FNV via xNVSE (the plugin starts Godot), loads a save, takes Godot
screenshots, runs console commands, then quits everything and collects the results.

usage: python tools/fnv_test.py [--save autosave] [--shots 3,10,25] [--cmds "tfc;tm"]
                                [--duration 40] [--timeout 240]
Results: reports/test-<timestamp>/  (menu.png, world_*.png, result.json, GodotBridge.log,
godot.log, crashes.txt). Refuses to run while the game is already running.
"""
import argparse, datetime, json, os, shutil, subprocess, sys, time

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Fallout New Vegas"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GODOT_LOGS = os.path.join(os.environ["APPDATA"], "Godot", "app_userdata", "FNV Godot Renderer", "logs")


def running(name):
    out = subprocess.run(["tasklist", "/FI", f"IMAGENAME eq {name}"], capture_output=True, text=True).stdout
    return name.lower() in out.lower()


def kill(name):
    subprocess.run(["taskkill", "/F", "/IM", name], capture_output=True)


def crashes_since(t0):
    ps = ("Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=(Get-Date).AddSeconds(-%d)} -EA 0 | "
          "? { $_.Id -in 1000,1002 -and $_.Message -match 'FalloutNV|Godot' } | "
          "ForEach-Object { $_.TimeCreated.ToString('s') + ' ' + $_.Id + ' ' + (($_.Message -split \"`n\")[0..4] -join ' | ') }") % int(time.time() - t0 + 5)
    return subprocess.run(["powershell", "-NoProfile", "-Command", ps], capture_output=True, text=True).stdout.strip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--save", default="autosave")
    ap.add_argument("--shots", default="3,10,25")
    ap.add_argument("--cmds", default="")
    ap.add_argument("--duration", type=float, default=40)
    ap.add_argument("--timeout", type=float, default=240)
    a = ap.parse_args()
    if running("FalloutNV.exe"):
        sys.exit("FalloutNV is running - close it first (the test starts its own instance).")
    stamp = datetime.datetime.now().strftime("%Y-%m-%dT%H-%M-%S")
    out = os.path.join(ROOT, "reports", "test-" + stamp)
    os.makedirs(out, exist_ok=True)
    env = dict(os.environ, FNV_AUTOLOAD=a.save, FNV_TEST_OUT=out, FNV_TEST_SHOTS=a.shots,
               FNV_TEST_CMDS=a.cmds, FNV_TEST_DURATION=str(a.duration))
    t0 = time.time()
    subprocess.Popen([os.path.join(GAME, "nvse_loader.exe")], cwd=GAME, env=env)
    time.sleep(8)
    while time.time() - t0 < a.timeout and running("FalloutNV.exe"):
        time.sleep(2)
    timed_out = running("FalloutNV.exe")
    if timed_out:
        kill("FalloutNV.exe")
    time.sleep(3)
    # the renderer started by this test quits by itself; stop it if it hangs (never the editor)
    subprocess.run(["powershell", "-NoProfile", "-Command",
                    "Get-Process Godot* -EA 0 | ? { $_.StartTime -gt (Get-Date).AddSeconds(-%d) -and "
                    "$_.MainWindowTitle -notmatch 'Project Manager|Godot Engine -' } | Stop-Process -Force" % int(time.time() - t0 + 5)],
                   capture_output=True)
    shutil.copy(os.path.join(GAME, "GodotBridge.log"), out)
    if os.path.exists(os.path.join(GODOT_LOGS, "godot.log")):
        shutil.copy(os.path.join(GODOT_LOGS, "godot.log"), out)
    cr = crashes_since(t0)
    with open(os.path.join(out, "crashes.txt"), "w") as f:
        f.write(cr or "none")
    # summary
    print("results:", out)
    print("timed out:", timed_out, "| crashes:", "none" if not cr else cr)
    rp = os.path.join(out, "result.json")
    if os.path.exists(rp):
        r = json.load(open(rp))
        print("world loaded:", r["world_loaded"], "at %.1fs" % r["world_loaded_at_s"], "| refs", r["refs"], "lands", r["lands"],
              "actors", r["actors"], "| first person:", r["first_person"], "| cell", r["cell"], "ws", r["worldspace"])
        if r["samples"]:
            print("last sample:", r["samples"][-1]["prof"].replace("\n", " | "))
    else:
        print("no result.json (Godot test runner did not finish)")
    gl = os.path.join(out, "godot.log")
    if os.path.exists(gl):
        errs = [l.strip() for l in open(gl, errors="replace") if "SCRIPT ERROR" in l or "SHADER ERROR" in l]
        print("godot script/shader errors:", len(errs), *(errs[:5]), sep="\n  ")
    print("screenshots:", ", ".join(sorted(f for f in os.listdir(out) if f.endswith(".png"))))


if __name__ == "__main__":
    main()
