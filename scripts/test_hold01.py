"""Run the frozen HOLD01 tests using only this repository's sources.

Quick: key-hold RTL and the shipped web app's device-readback workflow.
Integration: real eight-voice RTL, modelled PLL/ADC, UART/I2S/output checks.
"""
from pathlib import Path
import argparse
import json
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/tests"
SRC = ROOT / "fpga/c_u1_full/src"
SIM = ROOT / "sim/integration"


def executable(value, name):
    found = shutil.which(value or name)
    if not found:
        raise RuntimeError(f"Cannot find {value or name}; install it or pass --{name} PATH")
    return str(Path(found).resolve())


def run(command, log, cwd, timeout, marker=None):
    started = time.monotonic()
    print(f"Running {log.relative_to(ROOT)}", flush=True)
    with log.open("w", encoding="utf-8") as stream:
        completed = subprocess.run(command, cwd=cwd, stdout=stream,
                                   stderr=subprocess.STDOUT, timeout=timeout)
    text = log.read_text(encoding="utf-8", errors="replace")
    if completed.returncode or (marker and marker not in text):
        print(text[-6000:], file=sys.stderr)
        raise RuntimeError(f"Failed: {log.relative_to(ROOT)} (exit {completed.returncode})")
    for line in text.splitlines():
        if "RESULT:" in line:
            print(line, flush=True)
    return {"status": "PASS", "seconds": round(time.monotonic() - started, 3),
            "log": log.relative_to(ROOT).as_posix()}


def modelsim(args, target, files, top, marker, primitive=None):
    vsim = Path(executable(args.vsim, "vsim"))
    ini = Path(args.modelsim_ini).resolve() if args.modelsim_ini else vsim.parent.parent / "modelsim.ini"
    if not ini.is_file():
        raise RuntimeError("ModelSim modelsim.ini not found; pass --modelsim-ini PATH")
    local_ini = target / "modelsim.ini"
    shutil.copyfile(ini, local_ini)
    local_ini.chmod(0o666)
    work = (target / "work").as_posix()
    commands = ["onerror {quit -code 2 -f}",
                f"if {{![file exists {{{work}}}]}} {{vlib {{{work}}}}}", f"vmap work {{{work}}}"]
    if primitive:
        commands.append(f"vlog {{{primitive.as_posix()}}}")
    commands.append("vlog -sv {+incdir+" + SIM.as_posix() + "} " +
                    " ".join("{" + p.as_posix() + "}" for p in files))
    if args.compile_only:
        commands.append('puts "HOLD01_COMPILE_RESULT: PASS"')
        marker = "HOLD01_COMPILE_RESULT: PASS"
    else:
        commands += [f"vsim -onfinish stop work.{top}", "run -all"]
    commands.append("quit -code 0 -f")
    script = target / "run.do"
    script.write_text("\n".join(commands) + "\n", encoding="utf-8")
    return run([str(vsim), "-c", "-modelsimini", str(local_ini), "-do", str(script)],
               target / "run-modelsim.log", target, args.timeout, marker)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=("quick", "integration", "all"), default="quick")
    parser.add_argument("--simulator", choices=("iverilog", "modelsim"), default="iverilog")
    parser.add_argument("--iverilog", help="Icarus compiler path; defaults to PATH")
    parser.add_argument("--vvp", help="Icarus runtime path; defaults to PATH")
    parser.add_argument("--node", help="Node.js path; defaults to PATH")
    parser.add_argument("--vsim", help="ModelSim vsim executable; defaults to PATH")
    parser.add_argument("--modelsim-ini", help="ModelSim configuration; defaults to installation root")
    parser.add_argument("--gowin-simlib", help="Gowin IDE simlib/gw5a/prim_sim.v; required for integration")
    parser.add_argument("--compile-only", action="store_true",
                        help="Only compile the integration test; requires --suite integration")
    parser.add_argument("--timeout", type=int, default=3600,
                        help="Maximum seconds for each test command (default: 3600)")
    args = parser.parse_args()
    if args.compile_only and args.suite != "integration":
        parser.error("--compile-only requires --suite integration")
    if args.timeout < 1:
        parser.error("--timeout must be positive")
    compiler = executable(args.iverilog, "iverilog") if args.simulator == "iverilog" else None
    runtime = executable(args.vvp, "vvp") if args.simulator == "iverilog" and not args.compile_only else None
    OUT.mkdir(parents=True, exist_ok=True)
    report = {"suite": args.suite, "simulator": args.simulator,
              "compile_only": args.compile_only, "checks": {}}
    try:
        if args.suite in ("quick", "all"):
            node = executable(args.node, "node")
            target = OUT / "keys"
            target.mkdir(exist_ok=True)
            binary = target / "keys.vvp"
            files = [SRC / "key_hold_u1.v", ROOT / "sim/c_control/tb_key_hold.sv"]
            if args.simulator == "modelsim":
                report["checks"]["keys"] = modelsim(args, target, files, "tb_key_hold", "HOLD01_KEYS_RESULT: PASS")
            else:
                report["checks"]["keys_compile"] = run(
                    [compiler, "-g2012", "-s", "tb_key_hold", "-o", str(binary), *map(str, files)],
                    target / "compile.log", ROOT, args.timeout)
                report["checks"]["keys"] = run([runtime, str(binary)], target / "run.log",
                                              target, args.timeout, "HOLD01_KEYS_RESULT: PASS")
            report["checks"]["app"] = run(
                [node, str(ROOT / "sim/c_comm/test_hold01_workflows.mjs")],
                OUT / "app.log", ROOT, args.timeout, "HOLD01_APP_RESULT: PASS")
        if args.suite in ("integration", "all"):
            if not args.gowin_simlib or not Path(args.gowin_simlib).is_file():
                raise RuntimeError("Integration requires --gowin-simlib pointing to Gowin IDE simlib/gw5a/prim_sim.v")
            primitive = Path(args.gowin_simlib).resolve()
            target = OUT / "integration"
            target.mkdir(exist_ok=True)
            shutil.copyfile(SIM / "score.hex", target / "score.hex")
            files = sorted(p for p in SRC.glob("*.v")
                           if p.name not in ("audio_clock_gen.v", "gowin_adc.v"))
            files += [SIM / "audio_clock_gen_mock.v", SIM / "gowin_adc_mock.v", SIM / "tb.sv"]
            binary = target / "integration.vvp"
            if args.simulator == "modelsim":
                name = "integration_compile" if args.compile_only else "integration"
                report["checks"][name] = modelsim(args, target, files, "tb_c_u1_full", "C_U1_FULL_RESULT: PASS", primitive)
            else:
                report["checks"]["integration_compile"] = run(
                    [compiler, "-g2012", "-s", "tb_c_u1_full", "-I", str(SIM),
                     "-o", str(binary), str(primitive), *map(str, files)], target / "compile.log", ROOT, args.timeout)
            if not args.compile_only:
                if args.simulator == "iverilog":
                    report["checks"]["integration"] = run(
                        [runtime, str(binary)], target / "run.log", target, args.timeout,
                        "C_U1_FULL_RESULT: PASS")
                report["checks"]["output"] = run(
                    [sys.executable, str(SIM / "check_output.py"),
                     str(target / ("run-modelsim.log" if args.simulator == "modelsim" else "run.log"))],
                    target / "output.log", target, args.timeout, "C_U1_OUTPUT_RESULT: PASS")
        report["status"] = "PASS"
    except (RuntimeError, subprocess.TimeoutExpired, OSError) as error:
        report["status"] = "FAIL"
        report["error"] = str(error)
        raise
    finally:
        name = args.suite + ("-compile" if args.compile_only else "") + "-verification.json"
        (OUT / name).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("HOLD01_TEST_RESULT: PASS" + (" (compile only; no integration simulation run)"
                                       if args.compile_only else ""))


if __name__ == "__main__":
    main()
