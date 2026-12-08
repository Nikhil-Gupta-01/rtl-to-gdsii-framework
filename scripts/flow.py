#!/usr/bin/env python3

import os
import argparse
import sys
import json
import shlex
import csv
import math
import re
from datetime import datetime
from pathlib import Path

import yaml


# ============================================================
# CONFIGURATION READER
# ============================================================

ROOT = Path(
    os.environ.get("PROJECT_ROOT", str(Path.cwd()))
).resolve()

FLOW_FILE = ROOT / "config.yaml"

def load_config():
    if not FLOW_FILE.is_file():
        raise FileNotFoundError(
            f"Configuration file not found: {FLOW_FILE}"
        )
    with FLOW_FILE.open("r", encoding="utf-8") as file:
        config = yaml.safe_load(file)
    if not isinstance(config, dict):
        raise ValueError("flow.yaml must contain a YAML mapping")
    return config


def get_value(config, key):
    value = config
    for part in key.split("."):
        if not isinstance(value, dict) or part not in value:
            raise KeyError(f"Configuration key not found: {key}")
        value = value[part]
    return value


def scalar_text(value):
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (str, int, float)):
        return str(value)
    raise ValueError("Expected a scalar configuration value")


def print_value(value, output_format):
    if output_format == "json":
        print(json.dumps(value, indent=2))
    elif output_format == "shell":
        values = value if isinstance(value, list) else [value]
        print(" ".join(shlex.quote(scalar_text(item)) for item in values))
    elif output_format == "lines":
        if isinstance(value, list):
            for item in value:
                print(scalar_text(item))
        elif isinstance(value, dict):
            for key in value:
                print(key)
        else:
            print(scalar_text(value))
    else:
        if isinstance(value, (list, dict)):
            print(json.dumps(value))
        else:
            print(scalar_text(value))


def config_main(argv=None):
    parser = argparse.ArgumentParser(
        description="Read project configuration from flow.yaml"
    )
    parser.add_argument("key", help="Configuration key using dot notation")
    parser.add_argument("--format", choices=["text", "json", "shell", "lines"], default="text")
    parser.add_argument("--default", default=None, help="Fallback value if the key does not exist")
    args = parser.parse_args(argv)
    try:
        config = load_config()
        try:
            value = get_value(config, args.key)
        except KeyError:
            if args.default is None:
                raise
            value = args.default
        print_value(value, args.format)
    except (OSError, ValueError, KeyError, TypeError, yaml.YAMLError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)


# ============================================================
# SHARED PROJECT SETTINGS (loaded only for reporting)
# ============================================================

def initialize_project():
    global FLOW, DESIGN, OUTPUTS, REPORTS, SUMMARY, DESIGN_NAME, DESIGN_DIR
    FLOW = load_config()
    DESIGN = FLOW["design"]["name"]
    OUTPUTS = FLOW.get("outputs", {})
    REPORTS = ROOT / OUTPUTS.get("reports", "reports")
    SUMMARY = ROOT / FLOW.get("reporting", {}).get(
        "output_dir", str(REPORTS / "summary")
    )
    DESIGN_NAME = FLOW["design"]["name"]
    DESIGN_DIR = ROOT / FLOW.get("openlane", {}).get(
        "design_dir", "reports/rtl-to-gds"
    )


# ============================================================
# READ FILES
# ============================================================

def read_text(path):

    if not path.is_file():
        return ""

    return path.read_text(
        encoding="utf-8",
        errors="replace"
    )


def read_json(path):

    if not path.is_file():
        return None

    with path.open(encoding="utf-8") as file:
        return json.load(file)


def read_csv(path):

    if not path.is_file():
        return []

    with path.open(
        encoding="utf-8",
        newline=""
    ) as file:

        return list(csv.DictReader(file))


# ============================================================
# DISPLAY PROJECT-RELATIVE PATHS
# ============================================================

def display_path(path):

    try:
        return str(path.resolve().relative_to(ROOT))

    except ValueError:
        return str(path.resolve())


# ============================================================
# SELECT LATEST RUN
# ============================================================

def latest_run(directory):

    if not directory.is_dir():
        return None

    runs = [

        path for path in directory.iterdir()

        if path.is_dir()
        and path.name.startswith("RUN_")

    ]

    if not runs:
        return None

    return max(
        runs,
        key=lambda path: path.stat().st_mtime
    )


# ============================================================
# TOOL EXECUTION STATUS
# ============================================================

def log_status(path):

    if not path.is_file():
        return "NOT RUN"

    text = read_text(path)

    tool_codes = re.findall(
        r"^TOOL EXIT CODE:\s*(\d+)\s*$",
        text,
        re.MULTILINE
    )

    log_codes = re.findall(
        r"^LOG EXIT CODE:\s*(\d+)\s*$",
        text,
        re.MULTILINE
    )

    if not tool_codes or not log_codes:
        return "INCONCLUSIVE"

    tool_rc = int(tool_codes[-1])
    log_rc = int(log_codes[-1])

    if tool_rc == 124:
        return "TIMEOUT"

    if tool_rc != 0 or log_rc != 0:
        return "FAIL"

    return "PASS"


# ============================================================
# DIRECTED SIMULATION STATUS
# ============================================================

def simulation_status(path):

    status = log_status(path)

    if status != "PASS":
        return status

    # Exclude command header and exit-code footer.

    text = "\n".join(
        read_text(path).splitlines()[2:-3]
    )

    simulation = FLOW.get("simulation", {})

    pass_marker = simulation.get("pass_marker", "")

    fail_marker = simulation.get("fail_marker", "")

    if fail_marker and fail_marker in text:
        return "FAIL"

    if not pass_marker:
        return "INCONCLUSIVE"

    if pass_marker not in text:
        return "FAIL"

    return "PASS"


# ============================================================
# COLLECT FRONT-END EXECUTION RESULTS
# ============================================================

def frontend_results(configuration):

    stages = {

        "Elaboration":
            REPORTS / "elaboration"
            / configuration / "elaboration.log",

        "Verible lint":
            REPORTS / "lint"
            / configuration / "verible.log",

        "Verilator lint":
            REPORTS / "lint"
            / configuration / "verilator.log",

        "Compilation":
            REPORTS / "compile"
            / configuration / "compile.log",

        "Directed simulation":
            REPORTS / "simulation"
            / configuration / "simulation.log",

        "Generic synthesis":
            REPORTS / "synthesis"
            / configuration / "generic.log",

        "Technology mapping":
            REPORTS / "synthesis"
            / configuration / "technology_mapping.log",

        "Schematic generation":
            REPORTS / "synthesis"
            / configuration / "schematic.log"

    }

    results = []

    for stage, logfile in stages.items():

        if stage == "Directed simulation":
            status = simulation_status(logfile)

        else:
            status = log_status(logfile)

        results.append({

            "stage": stage,
            "configuration": configuration,
            "status": status,
            "log": display_path(logfile)

        })

    return results


# ============================================================
# COLLECT BATCH TEST RESULTS
# ============================================================

def batch_results(stage, selected_run=None):

    stage_directories = {
    "regression": "regression",
    "coverage": "code_coverage",
    "invalid_params": "invalid_params",
    "fault_injection": "fault_injection"
    }

    directory = REPORTS / stage_directories.get(stage, stage)

    if selected_run:

        run = directory / selected_run

        if not run.is_dir():
            raise ValueError(
                f"Run not found: {run}"
            )

    else:

        if (directory / "summary.csv").is_file():
            run = directory
        else:
            run = latest_run(directory)

    if run is None:

        return {

            "run": None,
            "status": "NOT RUN",
            "total": 0,
            "counts": {},
            "tests": []

        }

    csv_path = run / "summary.csv"

    rows = read_csv(csv_path)

    counts = {}

    for row in rows:

        status = row.get(
            "status", "UNKNOWN"
        )

        counts[status] = counts.get(
            status, 0
        ) + 1


    successful = {"PASS", "DETECTED"}

    summary = read_text(run / "summary.log")

    completion_markers = {

        "regression":
            "ALL REGRESSION TESTS PASSED",

        "coverage":
            "CODE COVERAGE FLOW PASSED",

        "invalid_params":
            "ALL NEGATIVE PARAMETER TESTS PASSED",

        "fault_injection":
            "ALL CONFIGURED FAULTS DETECTED"

    }

    marker = completion_markers.get(stage, "")

    if not rows:

        overall = "INCONCLUSIVE"

    elif any(

        status not in successful
        for status in counts

    ):

        overall = "FAIL"

    elif marker and marker in summary:

        overall = "PASS"

    elif "FAILED" in summary:

        overall = "FAIL"

    else:

        overall = "INCONCLUSIVE"


    return {

        "run": display_path(run),
        "status": overall,
        "total": len(rows),
        "counts": counts,
        "tests": rows

    }


# ============================================================
# SAFE NUMERICAL VALUE
# ============================================================

def number(value):

    if isinstance(value, bool):
        return None

    if isinstance(value, (int, float)):

        if math.isfinite(value):
            return value

    return None


# ============================================================
# EXTRACT LCOV LINE COVERAGE
# ============================================================

def lcov_metrics(path):

    if not path.is_file():
        return None

    lines_found = 0

    lines_hit = 0

    for line in read_text(path).splitlines():

        if line.startswith("LF:"):

            lines_found += int(
                line.split(":", 1)[1]
            )

        elif line.startswith("LH:"):

            lines_hit += int(
                line.split(":", 1)[1]
            )

    if lines_found == 0:
        return None

    return {

        "lines_found": lines_found,
        "lines_hit": lines_hit,

        "line_coverage_percent":

            round(
                100 * lines_hit / lines_found,
                2
            ),

        "source": display_path(path)

    }


# ============================================================
# COLLECT COVERAGE RESULTS
# ============================================================

def coverage_results(batch):

    if not batch["run"]:
        return {}

    run = ROOT / batch["run"]

    results = {}

    for configuration in sorted(run.iterdir()):

        if not configuration.is_dir():
            continue

        config_results = {

            "seeds": {},
            "merged": None

        }

        for seed_dir in sorted(
            configuration.glob("seed_*")
        ):

            metrics = lcov_metrics(
                seed_dir / "coverage.info"
            )

            if metrics:

                config_results["seeds"][
                    seed_dir.name
                ] = metrics

        merged = configuration / "merged"

        merged_metrics = lcov_metrics(
            merged / "coverage.info"
        )

        if merged_metrics:

            included = read_text(
                merged / "included_databases.txt"
            ).splitlines()

            merged_metrics["included_runs"] = len(
                included
            )

            config_results["merged"] = merged_metrics

        results[
            configuration.name
        ] = config_results

    return results


# ============================================================
# EXTRACT YOSYS SYNTHESIS STATISTICS
# ============================================================

def synthesis_metrics(configuration, mapped=False):

    directory = (

        REPORTS / "synthesis" / configuration

    )

    logfile = directory / (

        "technology_mapping.log"

        if mapped

        else "generic.log"

    )

    if log_status(logfile) != "PASS":

        return {

            "status": log_status(logfile)

        }

    text = read_text(logfile)

    patterns = {

        "wires":

            r"Number of wires:\s*(\d+)",

        "wire_bits":

            r"Number of wire bits:\s*(\d+)",

        "cells":

            r"Number of cells:\s*(\d+)",

        "memories":

            r"Number of memories:\s*(\d+)",

        "memory_bits":

            r"Number of memory bits:\s*(\d+)",

        "processes":

            r"Number of processes:\s*(\d+)"

    }

    results = {

        "status": "PASS",
        "source": display_path(logfile)

    }

    for name, pattern in patterns.items():

        matches = re.findall(pattern, text)

        results[name] = (

            int(matches[-1])

            if matches

            else None

        )

    area = re.findall(

        r"Chip area for .*?:\s*([0-9.eE+-]+)",

        text

    )

    results["reported_cell_area"] = (

        float(area[-1])

        if area

        else None

    )

    return results


# ============================================================
# OPENLANE METRICS
# ============================================================

PHYSICAL_METRICS = {

    "timing": {

        "Setup worst slack":
            ("timing__setup__ws", "ns", 1),

        "Hold worst slack":
            ("timing__hold__ws", "ns", 1),

        "Setup TNS":
            ("timing__setup__tns", "ns", 1),

        "Hold TNS":
            ("timing__hold__tns", "ns", 1)

    },

    "area": {

        "Standard-cell area":
            ("design__instance__area__stdcell", "um²", 1),

        "Core area":
            ("design__core__area", "um²", 1),

        "Die area":
            ("design__die__area", "um²", 1),

        "Utilization":
            ("design__instance__utilization", "%", 100),

        "Instance count":
            ("design__instance__count", "", 1)

    },

    "power": {

        "Internal power":
            ("power__internal__total", "mW", 1000),

        "Switching power":
            ("power__switching__total", "mW", 1000),

        "Leakage power":
            ("power__leakage__total", "mW", 1000),

        "Total power":
            ("power__total", "mW", 1000)

    },

    "physical_verification": {

        "Magic DRC":
            ("magic__drc_error__count", "", 1),

        "KLayout DRC":
            ("klayout__drc_error__count", "", 1),

        "LVS errors":
            ("design__lvs_error__count", "", 1),

        "Antenna violations":
            ("route__antenna_violation__count", "", 1),

        "Routed wirelength":
            ("route__wirelength", "um", 1)

    }

}


# ============================================================
# COLLECT PHYSICAL DESIGN RESULTS
# ============================================================

def physical_results(configuration, selected_run=None):

    design_dir = ROOT / FLOW.get(
        "openlane", {}
    ).get(
        "design_dir", "reports/rtl-to-gds"
    )

    runs_dir = design_dir / "runs"

    if selected_run:

        run = Path(selected_run)

        if not run.is_absolute():
            run = ROOT / run

        if not run.is_dir():

            run = runs_dir / selected_run

        if not run.is_dir():
            raise ValueError(
                f"Physical run not found: {run}"
            )

    else:

        candidates = []

        if runs_dir.is_dir():

            candidates = [

                path

                for path in runs_dir.iterdir()

                if path.is_dir()

                and (
                    path.name == f"RUN_{configuration}"
                    or path.name.startswith(
                        f"RUN_{configuration}_"
                    )
                )

            ]

        run = max(

            candidates,

            key=lambda path: path.stat().st_mtime,

            default=None

        )

    if run is None:

        return {

            "status": "NOT RUN",
            "run": None

        }

    metrics_path = run / "final" / "metrics.json"

    raw = read_json(metrics_path)

    execution = (

        design_dir / "execution" / run.name

    )

    summary = read_text(
        execution / "summary.log"
    )

    match = re.search(

        r"^Status\s*:\s*(\w+)",

        summary,

        re.MULTILINE

    )

    status = match.group(1) if match else "INCONCLUSIVE"

    if not isinstance(raw, dict):

        return {

            "status": (

                status

                if status != "PASS"

                else "INCONCLUSIVE"

            ),

            "run": display_path(run),

            "metrics": {}

        }

    result = {

        "status": status,

        "run": display_path(run),

        "source": display_path(metrics_path),

        "metrics": {},

        "gds_files": [

            display_path(path)

            for path in (run / "final").rglob("*.gds")

            if path.is_file()
            and path.stat().st_size > 0

        ]

    }

    # Normalize the available metrics.

    for category, fields in PHYSICAL_METRICS.items():

        result["metrics"][category] = {}

        for label, (key, unit, scale) in fields.items():

            value = number(raw.get(key))

            result["metrics"][category][label] = {

                "value": (

                    value * scale

                    if value is not None

                    else None

                ),

                "unit": unit,

                "source_key": key

            }

    return result


# ============================================================
# FORMAT METRICS
# ============================================================

def format_metric(value, unit=""):

    if value is None:
        return "N/A"

    if isinstance(value, int):
        text = str(value)

    elif isinstance(value, float):

        text = f"{value:.8g}"

    else:
        text = str(value)

    return f"{text} {unit}".strip()


# ============================================================
# GENERATE MARKDOWN REPORT
# ============================================================

def generate_markdown(data, output):

    lines = [

        f"# {DESIGN} — EDA Execution Report",

        "",

        f"Generated: {data['generated_at']}",

        "",

        f"Configuration: `{data['configuration']}`",

        "",

        "## 1. Parameter Configuration",

        "",

        "| Parameter | Value |",

        "|---|---|"

    ]

    for key, value in data["parameters"].items():

        lines.append(
            f"| {key} | {value} |"
        )

    if not data["parameters"]:

        lines.append(
            "| No parameter overrides | — |"
        )


    # --------------------------------------------------------
    # FRONT-END EXECUTION
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 2. RTL and Front-End Execution",

        "",

        "| Stage | Status | Evidence |",

        "|---|---|---|"

    ])

    for row in data["frontend"]:

        lines.append(

            f"| {row['stage']} "

            f"| {row['status']} "

            f"| `{row['log']}` |"

        )


    # --------------------------------------------------------
    # VERIFICATION RESULTS
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 3. Verification Results",

        "",

        "| Operation | Status | Results |",

        "|---|---|---|"

    ])

    for name, result in data["verification"].items():

        counts = ", ".join(

            f"{status}: {count}"

            for status, count in result["counts"].items()

        )

        lines.append(

            f"| {name} "

            f"| {result['status']} "

            f"| {counts or 'N/A'} |"

        )

    for name, result in data["verification"].items():

        if result["run"]:

            lines.append(

                f"\n- {name} evidence: "

                f"`{result['run']}`"

            )


    # --------------------------------------------------------
    # COVERAGE
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 4. Code Coverage",

        "",

        "| Configuration | Run | Line coverage |",

        "|---|---|---:|"

    ])

    for configuration, result in data["coverage"].items():

        for seed, metrics in result["seeds"].items():

            value = metrics["line_coverage_percent"]

            lines.append(

                f"| {configuration} "

                f"| {seed} | {value}% |"

            )

        if result["merged"]:

            value = result["merged"][
                "line_coverage_percent"
            ]

            included = result["merged"][
                "included_runs"
            ]

            lines.append(

                f"| {configuration} "

                f"| Merged ({included} runs) "

                f"| {value}% |"

            )

    if not data["coverage"]:

        lines.append("| N/A | N/A | N/A |")

    lines.extend([

        "",

        "Coverage above refers to the LCOV line metric.",

        "It does not establish verification completeness."

    ])


    # --------------------------------------------------------
    # SYNTHESIS
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 5. Synthesis Results",

        "",

        "| Metric | Generic | Technology mapped |",

        "|---|---:|---:|"

    ])

    generic = data["synthesis"]["generic"]

    mapped = data["synthesis"]["mapped"]

    for key in [

        "wires",
        "wire_bits",
        "cells",
        "memories",
        "memory_bits",
        "processes",
        "reported_cell_area"

    ]:

        label = key.replace("_", " ").title()

        lines.append(

            f"| {label} "

            f"| {format_metric(generic.get(key))} "

            f"| {format_metric(mapped.get(key))} |"

        )


    # --------------------------------------------------------
    # PHYSICAL DESIGN
    # --------------------------------------------------------

    physical = data["physical"]

    lines.extend([

        "",

        "## 6. Physical Design",

        "",

        f"Execution status: {physical['status']}",

        ""

    ])

    if physical.get("run"):

        lines.append(

            f"Run directory: `{physical['run']}`"

        )

    for category, metrics in physical.get(
        "metrics", {}
    ).items():

        lines.extend([

            "",

            f"### {category.replace('_', ' ').title()}",

            "",

            "| Metric | Value |",

            "|---|---:|"

        ])

        for label, metric in metrics.items():

            value = format_metric(

                metric["value"],

                metric["unit"]

            )

            lines.append(

                f"| {label} | {value} |"

            )


    # --------------------------------------------------------
    # ARTIFACTS
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 7. Physical Design Artifacts",

        ""

    ])

    for path in physical.get("gds_files", []):

        lines.append(f"- `{path}`")

    if not physical.get("gds_files"):

        lines.append("No GDSII artifact identified.")


    # --------------------------------------------------------
    # ENVIRONMENT
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 8. Recorded Tool Environment",

        ""

    ])

    environment = REPORTS / "ENV" / "versions.log"

    if environment.is_file():

        lines.extend([

            "```text",

            read_text(environment).strip(),

            "```"

        ])

    else:

        lines.append("Tool version log is unavailable.")


    # --------------------------------------------------------
    # REPORT LIMITATIONS
    # --------------------------------------------------------

    lines.extend([

        "",

        "## 9. Evidence and Limitations",

        "",

        "- Missing numerical metrics are reported as N/A.",

        "- Execution success does not establish sign-off.",

        "- Power values depend on analysis assumptions.",

        "- Selected stage results may originate from separate runs.",

        "- Current YAML may differ from historical run configurations.",

        "- Engineering conclusions require examination of raw reports."

    ])

    output.write_text(

        "\n".join(lines) + "\n",

        encoding="utf-8"

    )


# ============================================================
# GENERATE CSV SUMMARY
# ============================================================

def generate_csv(data, output):

    with output.open(

        "w",

        encoding="utf-8",

        newline=""

    ) as file:

        writer = csv.writer(file)

        writer.writerow([

            "category",

            "metric",

            "value",

            "unit",

            "evidence"

        ])

        for row in data["frontend"]:

            writer.writerow([

                "frontend",

                row["stage"],

                row["status"],

                "",

                row["log"]

            ])

        for name, result in data["verification"].items():

            writer.writerow([

                "verification",

                name,

                result["status"],

                "",

                result["run"]

            ])

            for status, count in result["counts"].items():

                writer.writerow([

                    "verification",

                    f"{name}: {status}",

                    count,

                    "tests",

                    result["run"]

                ])

        physical = data["physical"]

        for category, metrics in physical.get(
            "metrics", {}
        ).items():

            for label, metric in metrics.items():

                writer.writerow([

                    category,

                    label,

                    metric["value"],

                    metric["unit"],

                    physical.get("source", "")

                ])


# ============================================================
# MAIN
# ============================================================

def report_main(argv=None):

    initialize_project()

    parser = argparse.ArgumentParser(

        description="Generate consolidated EDA report"

    )

    parser.add_argument("--config", default="")

    parser.add_argument("--run", default="")

    parser.add_argument("--regression-run", default="")

    parser.add_argument("--coverage-run", default="")

    parser.add_argument("--negative-run", default="")

    parser.add_argument("--fault-run", default="")

    args = parser.parse_args(argv)

    configuration = (

        args.config

        or FLOW.get("default_configuration", "default")

    )

    configurations = FLOW.get(

        "configurations", {"default": {}}

    )

    if configuration not in configurations:

        parser.error(

            f"Unknown configuration: {configuration}"

        )

    regression = batch_results(

        "regression", args.regression_run

    )

    coverage = batch_results(

        "coverage", args.coverage_run

    )

    negative = batch_results(

        "invalid_params", args.negative_run

    )

    faults = batch_results(

        "fault_injection", args.fault_run

    )

    data = {

        "design": DESIGN,

        "generated_at":

            datetime.now().astimezone().isoformat(),

        "configuration": configuration,

        "parameters": configurations[configuration],

        "frontend": frontend_results(configuration),

        "verification": {

            "Regression": regression,

            "Coverage": coverage,

            "Negative testing": negative,

            "Fault injection": faults

        },

        "coverage": coverage_results(coverage),

        "synthesis": {

            "generic":

                synthesis_metrics(configuration),

            "mapped":

                synthesis_metrics(
                    configuration, mapped=True
                )

        },

        "physical":

            physical_results(
                configuration, args.run
            )

    }

    output = SUMMARY / configuration

    output.mkdir(parents=True, exist_ok=True)

    markdown_file = output / "report.md"

    json_file = output / "metrics.json"

    csv_file = output / "summary.csv"

    generate_markdown(data, markdown_file)

    json_file.write_text(

        json.dumps(data, indent=2, allow_nan=False),

        encoding="utf-8"

    )

    generate_csv(data, csv_file)

    print("========================================")

    print("EDA REPORT GENERATED")

    print("========================================")

    print(f"Design        : {DESIGN}")

    print(f"Configuration : {configuration}")

    print(f"Markdown      : {markdown_file}")

    print(f"JSON          : {json_file}")

    print(f"CSV           : {csv_file}")

    print("========================================")


# ============================================================
# DASHBOARD COLORS
# ============================================================

BACKGROUND = "#0b1220"
PANEL_BACKGROUND = "#172033"
PANEL_BORDER = "#334155"

WHITE = "#ffffff"
TEXT = "#e2e8f0"
MUTED = "#94a3b8"

BLUE = "#38bdf8"
GREEN = "#4ade80"
RED = "#f87171"


# ============================================================
# RESOLVE OPENLANE RUN DIRECTORY
# ============================================================

def resolve_run(run_string, configuration):

    if run_string:

        run = Path(run_string)

        if not run.is_absolute():
            run = ROOT / run

        if not run.is_dir():
            run = DESIGN_DIR / "runs" / run_string

    else:

        run = DESIGN_DIR / "runs" / f"RUN_{configuration}"

    if not run.is_dir():
        raise FileNotFoundError(
            f"OpenLane run not found: {run}"
        )

    return run.resolve()


# ============================================================
# LOAD OPENLANE METRICS
# ============================================================

def load_metrics(run_dir):

    metrics_file = run_dir / "final" / "metrics.json"

    if not metrics_file.is_file():
        raise FileNotFoundError(
            f"Metrics file not found: {metrics_file}"
        )

    with metrics_file.open(
        encoding="utf-8"
    ) as file:

        metrics = json.load(file)

    if not isinstance(metrics, dict):
        raise ValueError(
            "Expected metrics.json to contain a JSON object"
        )

    return metrics


# ============================================================
# LOAD RESOLVED OPENLANE CONFIGURATION
# ============================================================

def load_resolved_config(run_dir):

    config_file = run_dir / "resolved.json"

    if not config_file.is_file():
        return {}

    with config_file.open(
        encoding="utf-8"
    ) as file:

        data = json.load(file)

    return data if isinstance(data, dict) else {}


# ============================================================
# NORMALIZE METRICS
# ============================================================

def get_metric(metrics, category, label):

    key, unit, scale = PHYSICAL_METRICS[category][label]

    value = number(metrics.get(key))

    if value is None:
        return None, unit

    return value * scale, unit


# ============================================================
# FORMAT METRIC VALUE
# ============================================================

def dashboard_format_metric(value, unit="", decimals=3):

    if value is None:
        return "N/A"

    if unit == "%":
        return f"{value:,.2f}%"

    if decimals == 0:
        return f"{value:,.0f} {unit}".strip()

    return f"{value:,.{decimals}f} {unit}".strip()


# ============================================================
# METRIC STATUS COLORS
# ============================================================

def slack_color(value):

    if value is None:
        return MUTED

    return GREEN if value >= 0 else RED


def violation_color(value):

    if value is None:
        return MUTED

    return GREEN if value == 0 else RED


# ============================================================
# CREATE DASHBOARD PANEL
# ============================================================

def create_panel(fig, position, heading):

    ax = fig.add_axes(position)

    ax.set_facecolor(PANEL_BACKGROUND)

    ax.set_xlim(0, 1)
    ax.set_ylim(0, 1)

    ax.axis("off")

    ax.add_patch(

        Rectangle(
            (0, 0),
            1,
            1,
            transform=ax.transAxes,
            facecolor=PANEL_BACKGROUND,
            edgecolor=PANEL_BORDER,
            linewidth=1.2
        )

    )

    ax.text(
        0.05,
        0.90,
        heading,
        color=BLUE,
        fontsize=14,
        fontweight="bold",
        transform=ax.transAxes
    )

    return ax


# ============================================================
# DRAW INDIVIDUAL METRIC
# ============================================================

def draw_metric(ax, x, y, label, value, color=TEXT):

    ax.text(
        x,
        y,
        label,
        fontsize=10,
        color=MUTED,
        transform=ax.transAxes
    )

    ax.text(
        x,
        y - 0.12,
        value,
        fontsize=18,
        fontweight="bold",
        color=color,
        transform=ax.transAxes
    )


# ============================================================
# DRAW GROUP OF FOUR METRICS
# ============================================================

def draw_group(ax, metrics, category, fields):

    positions = [

        (0.06, 0.70),
        (0.54, 0.70),
        (0.06, 0.35),
        (0.54, 0.35)

    ]

    for field, position in zip(fields, positions):

        label, decimals, color_function = field

        value, unit = get_metric(
            metrics,
            category,
            label
        )

        if color_function is not None:

            color = color_function(value)

        else:

            color = TEXT if value is not None else MUTED

        draw_metric(

            ax,

            position[0],

            position[1],

            label,

            dashboard_format_metric(
                value,
                unit,
                decimals
            ),

            color

        )


# ============================================================
# CREATE PHYSICAL DESIGN DASHBOARD
# ============================================================

def create_dashboard(metrics, run_dir, output_path):

    global plt, Rectangle
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle

    resolved = load_resolved_config(run_dir)

    design_name = resolved.get(
        "DESIGN_NAME",
        DESIGN_NAME
    )

    pdk = resolved.get(
        "PDK",
        "Unknown PDK"
    )

    scl = resolved.get(
        "STD_CELL_LIBRARY",
        "Unknown library"
    )

    clock_period = number(
        resolved.get("CLOCK_PERIOD")
    )


    # --------------------------------------------------------
    # FIGURE SETTINGS
    # --------------------------------------------------------

    plt.rcParams.update({

        "font.family": "DejaVu Sans",

        "font.size": 10

    })

    fig = plt.figure(

        figsize=(16, 10),

        facecolor=BACKGROUND

    )


    # --------------------------------------------------------
    # DASHBOARD TITLE
    # --------------------------------------------------------

    fig.suptitle(

        f"{str(design_name).upper()} | "
        "PHYSICAL DESIGN DASHBOARD",

        fontsize=22,

        fontweight="bold",

        color=WHITE,

        y=0.97

    )

    fig.text(

        0.5,

        0.925,

        f"OpenLane 2  |  {pdk}  |  {scl}",

        ha="center",

        fontsize=11,

        color=MUTED

    )

    fig.text(

        0.5,

        0.890,

        f"Run: {run_dir.name}  |  "

        f"Clock period: "
        f"{dashboard_format_metric(clock_period, 'ns')}",

        ha="center",

        fontsize=10,

        color=MUTED

    )


    # --------------------------------------------------------
    # PANEL 1: STATIC TIMING ANALYSIS
    # --------------------------------------------------------

    timing_ax = create_panel(

        fig,

        [0.05, 0.51, 0.43, 0.34],

        "STATIC TIMING ANALYSIS"

    )

    draw_group(

        timing_ax,

        metrics,

        "timing",

        [

            ("Setup worst slack", 3, slack_color),

            ("Hold worst slack", 3, slack_color),

            ("Setup TNS", 3, slack_color),

            ("Hold TNS", 3, slack_color)

        ]

    )


    # --------------------------------------------------------
    # PANEL 2: AREA AND UTILIZATION
    # --------------------------------------------------------

    area_ax = create_panel(

        fig,

        [0.52, 0.51, 0.43, 0.34],

        "AREA & UTILIZATION"

    )

    draw_group(

        area_ax,

        metrics,

        "area",

        [

            ("Standard-cell area", 2, None),

            ("Core area", 2, None),

            ("Die area", 2, None),

            ("Utilization", 2, None)

        ]

    )


    # --------------------------------------------------------
    # PANEL 3: POWER ANALYSIS
    # --------------------------------------------------------

    power_ax = create_panel(

        fig,

        [0.05, 0.12, 0.43, 0.34],

        "POWER ESTIMATION"

    )

    draw_group(

        power_ax,

        metrics,

        "power",

        [

            ("Internal power", 6, None),

            ("Switching power", 6, None),

            ("Leakage power", 6, None),

            ("Total power", 6, None)

        ]

    )


    # --------------------------------------------------------
    # PANEL 4: PHYSICAL VERIFICATION
    # --------------------------------------------------------

    physical_ax = create_panel(

        fig,

        [0.52, 0.12, 0.43, 0.34],

        "PHYSICAL VERIFICATION"

    )

    draw_group(

        physical_ax,

        metrics,

        "physical_verification",

        [

            ("Magic DRC", 0, violation_color),

            ("KLayout DRC", 0, violation_color),

            ("LVS errors", 0, violation_color),

            ("Antenna violations", 0, violation_color)

        ]

    )


    # --------------------------------------------------------
    # ADDITIONAL PHYSICAL METRICS
    # --------------------------------------------------------

    wirelength, wirelength_unit = get_metric(

        metrics,

        "physical_verification",

        "Routed wirelength"

    )

    instances, _ = get_metric(

        metrics,

        "area",

        "Instance count"

    )

    fig.text(

        0.5,

        0.070,

        "Final routed wirelength: "

        + dashboard_format_metric(
            wirelength,
            wirelength_unit,
            2
        )

        + "     |     Instance count: "

        + dashboard_format_metric(instances, decimals=0),

        ha="center",

        fontsize=12,

        color=TEXT

    )

    fig.text(

        0.5,

        0.035,

        "Source: OpenLane final/metrics.json"
        "  |  N/A indicates unavailable metrics"
        "  |  Not a sign-off certificate",

        ha="center",

        fontsize=9,

        color=MUTED

    )


    # --------------------------------------------------------
    # SAVE DASHBOARD
    # --------------------------------------------------------

    output_path.parent.mkdir(

        parents=True,

        exist_ok=True

    )

    fig.savefig(

        output_path,

        dpi=200,

        facecolor=BACKGROUND,

        bbox_inches="tight"

    )

    plt.close(fig)

    print("========================================")

    print("PHYSICAL DESIGN DASHBOARD GENERATED")

    print("========================================")

    print(f"Design : {design_name}")

    print(f"Run    : {run_dir}")

    print(f"Output : {output_path}")

    print("========================================")


# ============================================================
# COMMAND LINE INTERFACE
# ============================================================

def dashboard_main(argv=None):

    initialize_project()

    parser = argparse.ArgumentParser(

        description="Generate physical design dashboard"

    )

    parser.add_argument(

        "run_dir",

        nargs="?",

        default="",

        help="OpenLane run directory or run tag"

    )

    parser.add_argument(

        "--config",

        default="",

        help="Parameter configuration"

    )

    parser.add_argument(

        "--output",

        type=Path,

        default=None,

        help="Dashboard output path"

    )

    args = parser.parse_args(argv)

    configuration = (

        args.config

        or FLOW.get(
            "default_configuration",
            "default"
        )

    )

    try:

        run_dir = resolve_run(

            args.run_dir,

            configuration

        )

        metrics = load_metrics(run_dir)

        output = args.output

        if output is None:

            output = DESIGN_DIR / f"{run_dir.name}_dashboard.png"

        elif not output.is_absolute():

            output = ROOT / output

        create_dashboard(

            metrics,

            run_dir,

            output

        )

    except (

        OSError,

        ValueError,

        KeyError

    ) as error:

        parser.exit(

            1,

            f"ERROR: {error}\n"

        )

# ============================================================
# COMMAND DISPATCHER
# ============================================================

def main():
    parser = argparse.ArgumentParser(description="EDA configuration and reporting utilities")
    parser.add_argument("command", choices=["config", "report", "dashboard"])
    if len(sys.argv) == 1 or sys.argv[1] in ("-h", "--help"):
        parser.print_help()
        return
    command = parser.parse_args(sys.argv[1:2]).command
    handlers = {"config": config_main, "report": report_main, "dashboard": dashboard_main}
    handlers[command](sys.argv[2:])


if __name__ == "__main__":
    main()
