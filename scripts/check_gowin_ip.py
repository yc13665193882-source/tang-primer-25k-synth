"""Check a locally generated Gowin ADC export against the HOLD01 configuration.

This validates the Verilog export format produced by Gowin V1.9.11.03.
It does not generate, download or license Gowin IP.
"""
from pathlib import Path
import argparse
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / "fpga/c_u1_full/src/gowin_adc.v"
PORTS = {
    "adcrdy": ("output", 1), "adcvalue": ("output", 14),
    "mdrp_rdata": ("output", 8), "vsenctl": ("input", 3),
    "adcen": ("input", 1), "drstn": ("input", 1),
    "adcreqi": ("input", 1), "adcmode": ("input", 1),
    "mdrp_clk": ("input", 1), "mdrp_wdata": ("input", 8),
    "mdrp_a_inc": ("input", 1), "mdrp_opcode": ("input", 2),
}
PARAMETERS = {
    "CLK_SEL": 0, "DIV_CTL": 0, "BUF_EN": 0b010000001000,
    **{f"BUF_BK{i}_VREF_EN": 0 for i in range(8)},
    "CSR_ADC_MODE": 1, "CSR_VSEN_CTRL": 0,
    "CSR_SAMPLE_CNT_SEL": 4, "CSR_RATE_CHANGE_CTRL": 5,
    "CSR_FSCAL": 653, "CSR_OFFSET": 0,
}


def number(value):
    value = re.sub(r"\s|_", "", value)
    match = re.fullmatch(r"\d+'([bBdDhH])([0-9a-fA-F]+)", value)
    if match:
        return int(match[2], {"b": 2, "d": 10, "h": 16}[match[1].lower()])
    if re.fullmatch(r"\d+", value):
        return int(value)
    raise ValueError(f"unsupported constant: {value}")


def check(path):
    if not path.is_file():
        raise ValueError(f"Missing local ADC export: {path}\n"
                         "Generate it with Gowin IP Core Generator; see docs/GOWIN_IP.md.")
    source = path.read_text(encoding="utf-8-sig")
    code = re.sub(r"/\*.*?\*/|//[^\n]*", "", source, flags=re.S)
    module = re.search(r"\bmodule\s+Gowin_ADC\s*\((.*?)\)\s*;", code, re.S)
    if not module or set(re.findall(r"\b\w+\b", module[1])) != set(PORTS):
        raise ValueError("Expected module Gowin_ADC with the 12 HOLD01 ports (no external clk).")
    found_ports = {}
    for direction, upper, lower, name in re.findall(
            r"\b(input|output)\s+(?:(?:wire|reg)\s+)?"
            r"(?:\[\s*(\d+)\s*:\s*(\d+)\s*\]\s*)?(\w+)\s*;", code):
        found_ports[name] = (direction, abs(int(upper) - int(lower)) + 1 if upper else 1)
    if found_ports != PORTS:
        raise ValueError(f"Port directions/widths differ from HOLD01: {found_ports}")
    instance = re.search(r"\bADC\s+(\w+)\s*\((.*?)\)\s*;", code, re.S)
    if not instance:
        raise ValueError("Expected the Gowin ADC primitive in generated Verilog format.")
    connections = dict(re.findall(r"\.(\w+)\s*\(\s*([^()]+?)\s*\)", instance[2]))
    expected = {name.upper(): name for name in PORTS}
    clk = connections.pop("CLK", None)
    if connections != expected:
        raise ValueError("ADC primitive port connections differ from HOLD01.")
    assignments = dict(re.findall(r"\bassign\s+(\w+)\s*=\s*([^;]+);", code))
    if clk is None or number(assignments.get(clk, clk)) != 0:
        raise ValueError("ADC primitive CLK must be tied to zero for internal OSC mode.")
    parameters = {}
    pattern = r"\bdefparam\s+" + re.escape(instance[1]) + r"\.(\w+)\s*=\s*([^;]+);"
    for name, value in re.findall(pattern, code):
        if name in parameters:
            raise ValueError(f"Duplicate parameter: {name}")
        parameters[name] = number(value)
    if parameters != PARAMETERS:
        differences = [f"{name}: expected {PARAMETERS.get(name)}, found {parameters.get(name)}"
                       for name in sorted(PARAMETERS.keys() | parameters.keys())
                       if PARAMETERS.get(name) != parameters.get(name)]
        raise ValueError("ADC parameters differ from HOLD01:\n  " + "\n  ".join(differences))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path,
                        help="Check this locally generated export instead of the project file")
    parser.add_argument("--install", action="store_true",
                        help="After validation, copy --source unchanged into the local project")
    args = parser.parse_args()
    if args.install and not args.source:
        parser.error("--install requires --source")
    path = (args.source or TARGET).resolve()
    try:
        check(path)
        if args.install and path != TARGET.resolve():
            TARGET.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, TARGET)
            print(f"Installed unchanged local export: {TARGET}")
    except (OSError, ValueError) as error:
        print(f"GOWIN_IP_RESULT: FAIL\n{error}", file=sys.stderr)
        return 1
    print("GOWIN_IP_RESULT: PASS (12 ports, 17 parameters, ADC connections)")
    print("Configuration check only; no IP generation, synthesis or licensing verification.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
