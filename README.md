# RTL-to-GDSII Framework

A centralized, configuration-driven automation framework for SystemVerilog RTL development, functional verification, synthesis and ASIC physical implementation using open-source EDA tools.

The framework separates project-specific design configuration from reusable execution logic. Multiple independent RTL repositories can use the same automation engine while retaining their own source files, builds, waveforms and engineering reports.

![Language](https://img.shields.io/badge/RTL-SystemVerilog-blue) ![Automation](https://img.shields.io/badge/Automation-GNU%20Make%20%7C%20Bash-orange) ![Configuration](https://img.shields.io/badge/Configuration-YAML-blueviolet) ![PDK](https://img.shields.io/badge/PDK-SKY130-green)

## 1. Features

- Centralized Makefile, Bash execution engine and Python configuration/reporting utilities.
- Automatic project scaffolding with RTL, testbench, constraints and documentation templates.
- Named parameter configurations and tool-specific parameter overrides.
- RTL elaboration, Verible and Verilator lint, Icarus Verilog simulation and GTKWave visualization.
- Seeded regression, Verilator code coverage, negative parameter testing and fault injection.
- Generic synthesis, Liberty-based technology mapping and schematic generation using Yosys.
- OpenLane 2 / OpenROAD physical implementation and layout visualization.
- Command logging, tool exit-code tracking, simulation result markers and configurable waveform retention.
- Markdown, JSON and CSV reporting utilities and physical-design metric visualization.

## 2. Architecture

```mermaid
flowchart TD
    U[Engineer: make target] --> P[Project Makefile]
    P --> M[Central Makefile]
    M --> S[Central flow.sh]
    S --> Y[Central flow.py: configuration reader]
    C[Project config.yaml] --> Y
    Y --> S
    R[Project RTL and testbenches] --> E[EDA tools]
    S --> E
    E --> O[Project builds / reports / waves]
    O --> D[flow.py: reports and dashboard]
```

Each project includes the central Makefile. The Bash engine reads its YAML configuration through the Python utility and executes the requested EDA stage relative to the project root. Shared execution scripts are maintained in one repository rather than copied into every project.

### Repository layout

```text
rtl-to-gdsii-framework/
├── Makefile                  # Central targets and dependencies
├── scripts/
│   ├── flow.sh               # EDA execution and logging
│   ├── flow.py               # Configuration and reporting
│   ├── create_project.sh     # Project generator
│   └── setup.sh              # User-local command installation
├── templates/
│   ├── Makefile
│   ├── config.yaml
│   ├── gitignore.template
│   ├── scripts/
│   ├── constraint/
│   ├── openlane/
│   └── docs/
├── examples/
│   └── counter/              # Reference integration project
├── tests/
├── docs/
├── .github/workflows/
├── .gitignore
├── LICENSE
└── README.md
```

## 3. Toolchain

| Stage | Tools |
|---|---|
| Automation | GNU Make, Bash, Python 3, PyYAML |
| Elaboration and simulation | Icarus Verilog, VVP |
| RTL lint | Verible, Verilator |
| Code coverage | Verilator, verilator_coverage, C++ compiler |
| Waveforms | GTKWave |
| Synthesis and mapping | Yosys, Liberty timing library |
| Schematic generation | Yosys, Graphviz |
| Physical implementation | OpenLane 2, OpenROAD, Docker, SKY130 PDK |
| Layout and physical verification | KLayout, Magic, Netgen (as required by the flow) |
| Dashboard | Matplotlib |

The framework targets an Ubuntu/Linux environment. Install the tools required by the stages you intend to run. `make doctor` reports executable availability; it does not install tools or establish that a complete EDA flow is operational.

## 4. Getting started

Clone the repository into the default framework location (replace the URL with an authorized repository URL if using a private copy):

```bash
mkdir -p ~/personal_workspace
cd ~/personal_workspace
git clone https://github.com/Nikhil-Gupta-01/rtl-to-gdsii-framework.git
cd rtl-to-gdsii-framework
```

Ensure Python dependencies are installed in your active Python environment (`PyYAML` for configuration; `matplotlib` for dashboards). Install the project creation command:

```bash
bash scripts/setup.sh
```

If `~/.local/bin` is not already on your PATH, add the following line once to `~/.bashrc`, then reload it:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

```bash
source ~/.bashrc
command -v create_project
```

Setup creates a symbolic link in `~/.local/bin`, not a duplicate copy of the generator. Updates to the original script are therefore available through the same command.

### Reference example

```bash
cd ~/personal_workspace/rtl-to-gdsii-framework/examples/counter
make validate
make doctor
make elaborate
make lint
make sim
make sim CONFIG=W16
make wave CONFIG=W16
```

## 5. Create an independent RTL project

From the repository or parent directory where the design should live:

```bash
cd ~/personal_workspace/rtl-ip-library
create_project sync_fifo
cd sync_fifo
make validate
make help
```

Custom module names and clock settings are supported by the generator:

```bash
create_project uart uart_top tb_uart
CLOCK_PORT=aclk CLOCK_PERIOD=5 create_project axi_slave
```

The clock period is expressed in nanoseconds. The generator refuses to overwrite an existing project directory.

```text
sync_fifo/
├── Makefile
├── config.yaml
├── README.md
├── .gitignore
├── rtl/sync_fifo.sv
├── tb/
│   ├── tb_sync_fifo.sv
│   └── tb_sync_fifo_regression.sv
├── tests/
├── scripts/
│   ├── .rules.verible
│   └── coverage_dut.vlt
├── constraint/design.sdc
├── openlane/config.json
└── docs/
    ├── architecture.md
    ├── specification.md
    ├── integration.md
    └── verification_plan.md
```

Generated RTL and testbench files are placeholders. Implement the design and verification logic, edit `config.yaml`, and review the constraints before running EDA stages. `make validate` checks the configuration and RTL file presence; it is not an RTL correctness check.

### Framework connection

The local project Makefile contains only the project location and central include:

```makefile
PROJECT_ROOT := $(CURDIR)
FRAMEWORK_ROOT ?= $(HOME)/personal_workspace/rtl-to-gdsii-framework
include $(FRAMEWORK_ROOT)/Makefile
```

For a framework installed elsewhere, pass `FRAMEWORK_ROOT=/absolute/path/to/framework` on the Make command line or export it in the shell. Run Make from the project root. Projects share the currently referenced framework version; for reproducible historical runs, record the framework Git revision alongside design results.

## 6. Project configuration

`config.yaml` is the source of project-specific settings. It defines module names, ordered source lists, include directories, macros, named parameter configurations, testbench settings, tool flags, library paths and output policies.

Example excerpt for a synchronous FIFO (adapt the generated full YAML rather than replacing it with this excerpt):

```yaml
design:
  name: sync_fifo
  rtl_top: sync_fifo
  tb_top: tb_sync_fifo

sources:
  rtl: [rtl/sync_fifo.sv]
  tb: [tb/tb_sync_fifo.sv]
  tests: []
  include_dirs: []
  defines: []

default_configuration: W8_D16
configurations:
  W8_D16:
    DATA_WIDTH: 8
    FIFO_DEPTH: 16
  W16_D32:
    DATA_WIDTH: 16
    FIFO_DEPTH: 32
```

```bash
make elaborate CONFIG=W8_D16
make sim CONFIG=W16_D32
make regression CONFIGS="W8_D16 W16_D32" SEEDS="101 202 303" CYCLES=1000
```

The simulation and regression testbench tops must expose and forward the relevant DUT parameters. Regression testbenches must implement the configured seed, cycle and waveform plusargs, as well as the configured PASS/FAIL result conventions. Update regression and coverage configuration lists when adding parameter configurations.

## 7. Command reference

All commands below are run from an individual project directory.

| Category | Command | Purpose |
|---|---|---|
| Environment | `make help` | Display available commands |
| | `make doctor` | Check tool availability |
| | `make versions` | Record tool versions |
| | `make validate` | Display and check project configuration |
| RTL | `make elaborate` | Elaborate RTL and generate elaboration netlist |
| | `make lint` | Run Verible and Verilator lint |
| | `make lint-verible` | Run Verible lint |
| | `make lint-verilator` | Run Verilator lint |
| Simulation | `make compile` | Compile RTL and testbench |
| | `make sim` | Compile and execute directed simulation |
| | `make wave` | Open a waveform in GTKWave |
| Verification | `make regression` | Execute configuration/seed regression |
| | `make code-coverage` | Run instrumented simulations and coverage reporting |
| | `make negative` | Test invalid parameter configurations |
| | `make fault-injection` | Compare baseline and faulty design behaviour |
| Synthesis | `make synth` | Generic synthesis and netlist generation |
| | `make synth-tech` | Technology mapping against a Liberty library |
| | `make schematic` | Generate mapped schematic |
| Physical design | `make physical` | Execute OpenLane RTL-to-GDSII flow |
| | `make layout` | Open a physical implementation stage in OpenROAD |
| | `make klayout` | Open generated GDSII in KLayout |
| Reporting | `make report` | Consolidate execution results |
| | `make dashboard` | Generate physical metrics dashboard |
| Combined | `make all` | Elaborate, lint, simulate and synthesize |
| | `make full` | Extended flow including regression, negative testing, coverage, mapping, physical design and reporting |
| Cleanup | `make clean` | Remove compiled builds, preserve reports and waveforms |

`make full` does not automatically run fault injection, schematic generation or dashboard generation. Those are separate targets.

### Runtime overrides

| Variable | Purpose |
|---|---|
| `CONFIG` | Select one named configuration |
| `CONFIGS` | Select a space-separated configuration list for batch testing |
| `SEED`, `SEEDS` | Override regression/coverage seeds |
| `CYCLES` | Override regression/coverage cycle count |
| `TIMEOUT` | Override supported simulation/test timeouts (seconds) |
| `WAVE` | Select a specific waveform |
| `RUN` | Select a physical run for visualization or reporting |
| `STAGE` | Select an OpenROAD layout stage |
| `SKY130_LIBERTY` | Supply a Liberty path when YAML leaves it empty |

## 8. Synthesis and physical implementation

```bash
make synth CONFIG=W8_D16
export SKY130_LIBERTY=/absolute/path/to/library.lib
make synth-tech CONFIG=W8_D16
make schematic CONFIG=W8_D16
make physical CONFIG=W8_D16
make dashboard CONFIG=W8_D16
```

Configure the actual Liberty file, PDK, RTL file list, clock ports, clock period and physical implementation constraints before use. The generated OpenLane JSON and SDC are single-clock starting templates, not complete sign-off constraints. Confirm that OpenLane actually consumes the intended constraints and parameter overrides.

## 9. Output organization

Outputs remain inside the RTL project, never in the shared automation directory during normal project execution.

```text
<project>/
├── builds/
│   ├── <CONFIG>/<TB_TOP>.vvp
│   ├── regression/
│   └── code_coverage/
├── waves/
│   ├── <CONFIG>/<DESIGN>.vcd
│   ├── regression/
│   └── code_coverage/
└── reports/
    ├── ENV/versions.log
    ├── elaboration/<CONFIG>/
    ├── lint/<CONFIG>/
    ├── compile/<CONFIG>/
    ├── simulation/<CONFIG>/
    ├── regression/
    ├── code_coverage/
    ├── invalid_params/
    ├── fault_injection/
    ├── synthesis/<CONFIG>/
    ├── physical_design/runs/RUN_<CONFIG>/
    └── summary/<CONFIG>/
```

Single-configuration outputs use stable names. Regression, coverage and negative/fault testing reset their respective generated batch directories; physical implementation overwrites its selected run. Archive important evidence before rerunning these stages. Generated build and waveform files are excluded from Git by the project ignore template.

## 10. Verification and reporting methodology

The execution engine records commands, tool output and tool/log exit codes. Directed and randomized simulation additionally check configured result markers. Regression compiles once per configuration and runs selected seeds. Coverage instrumentation can be restricted through project-specific Verilator control files, with per-seed and merged coverage artifacts.

Coverage metrics are evidence of exercised code, not proof of functional completeness. Timing, area, power and physical verification metrics must be interpreted with their actual constraints, corners and activity assumptions. Flow completion is not equivalent to ASIC sign-off.

## 11. Validation status and current limitations

- Centralized configuration loading, elaboration, both lint tools, directed simulation, parameter selection and waveform visualization have been exercised using the reference counter.
- Advanced EDA stages are implemented in the execution engine; full end-to-end validation in the centralized layout is performed per design.
- External project scaffolding should be checked with `make validate` and `make help` after creation.
- Consolidated reporting currently needs path alignment with the execution engine (compilation, environment, fixed batch directories, coverage and physical run naming). Inspect raw logs and metrics until that alignment is verified.
- Docker verification targets inherited from the execution flow need a container-accessible framework path and a suitable Dockerfile before use with external projects.
- Generated lint, coverage, SDC and OpenLane settings must be reviewed per project. Some YAML settings are reserved or not consumed by all execution stages.

## License

See the repository's `LICENSE` file for applicable terms.
