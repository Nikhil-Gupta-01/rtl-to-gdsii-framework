#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# PROJECT ROOT
# ============================================================

FRAMEWORK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT_ROOT="${PROJECT_ROOT:-$PWD}"

PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd)"

export PROJECT_ROOT

PYTHON="${PYTHON:-python3}"

CONFIG_READER="$FRAMEWORK_ROOT/scripts/flow.py"


# ============================================================
# READ YAML CONFIGURATION
# ============================================================

cfg() {
    "$PYTHON" "$CONFIG_READER" config "$@"
}


# ============================================================
# LOAD YAML LIST INTO A BASH ARRAY
# ============================================================

load_array() {

    local -n destination="$1"
    local key="$2"
    local values

    values="$(cfg "$key" --format lines --default "")" || return 1

    destination=()

    if [[ -n "$values" ]]; then
        mapfile -t destination <<< "$values"
    fi
}


# ============================================================
# ERROR HANDLING
# ============================================================

die() {
    echo "ERROR: $*" >&2
    exit 1
}


# ============================================================
# CHECK TOOL AVAILABILITY
# ============================================================

require_tool() {

    command -v "$1" >/dev/null 2>&1 ||
        die "Required tool not found: $1"
}


# ============================================================
# CHECK SOURCE FILES
# ============================================================

require_files() {

    local file

    for file in "$@"; do

        [[ -f "$file" ]] ||
            die "Required file not found: $file"

    done
}


# ============================================================
# LOAD PROJECT CONFIGURATION
# ============================================================

load_config() {

    cd "$PROJECT_ROOT" || die "Cannot enter project directory"

    DESIGN_NAME="$(cfg design.name)" || return 1
    RTL_TOP="$(cfg design.rtl_top)" || return 1

    TB_TOP="$(cfg simulation.top --default "")" || return 1

    if [[ -z "$TB_TOP" ]]; then
        TB_TOP="$(cfg design.tb_top --default "")" || return 1
    fi


    # Select parameter configuration

    if [[ -z "${CONFIG:-}" ]]; then
        CONFIG="$(cfg default_configuration --default default)" ||
            return 1
    fi


    # Source files

    load_array RTL_FILES sources.rtl || return 1
    load_array TB_FILES simulation.sources || return 1

    if (( ${#TB_FILES[@]} == 0 )); then
        load_array TB_FILES sources.tb || return 1
    fi

    load_array TEST_FILES sources.tests || return 1
    load_array INCLUDE_DIRS sources.include_dirs || return 1
    load_array DEFINES sources.defines || return 1


    # Output directories

    BUILDS="$(cfg outputs.builds --default builds)" || return 1
    REPORTS="$(cfg outputs.reports --default reports)" || return 1
    WAVES="$(cfg outputs.waves --default waves)" || return 1

    BUILD_DIR="$BUILDS/$CONFIG"
    REPORT_DIR="$REPORTS"
    WAVE_DIR="$WAVES/$CONFIG"


    # EDA executables

    IVERILOG="$(cfg tools.iverilog.executable --default iverilog)" ||
        return 1

    VVP="$(cfg tools.vvp.executable --default vvp)" ||
        return 1

    VERILATOR="$(cfg tools.verilator.executable --default verilator)" ||
        return 1

    VERIBLE="$(cfg tools.verible.executable \
        --default verible-verilog-lint)" || return 1

    YOSYS="$(cfg tools.yosys.executable --default yosys)" ||
        return 1

    GTKWAVE="$(cfg tools.gtkwave.executable --default gtkwave)" ||
        return 1

    DOT="$(cfg tools.graphviz.executable --default dot)" ||
        return 1

    OPENLANE="$(cfg tools.openlane.executable --default openlane)" ||
        return 1


    # EDA tool flags

    load_array IVERILOG_FLAGS tools.iverilog.flags || return 1
    load_array VVP_FLAGS tools.vvp.flags || return 1
    load_array VERILATOR_FLAGS tools.verilator.flags || return 1
    load_array VERIBLE_FLAGS tools.verible.flags || return 1
    load_array YOSYS_FLAGS tools.yosys.flags || return 1
    load_array GTKWAVE_FLAGS tools.gtkwave.flags || return 1
    load_array OPENLANE_FLAGS tools.openlane.flags || return 1

    if (( ${#IVERILOG_FLAGS[@]} == 0 )); then
        IVERILOG_FLAGS=(-g2012 -Wall)
    fi

    if (( ${#VERILATOR_FLAGS[@]} == 0 )); then
        VERILATOR_FLAGS=(--lint-only -Wall)
    fi


    # Verible rules

    VERIBLE_RULES="$(cfg tools.verible.rules --default "")" ||
        return 1


    # Prepare include and macro arguments

    prepare_source_args || return 1


    # Validate basic configuration

    [[ -n "$RTL_TOP" ]] ||
        die "RTL top module is empty"

    (( ${#RTL_FILES[@]} > 0 )) ||
        die "No RTL source files configured"

    [[ "$CONFIG" =~ ^[a-zA-Z0-9_-]+$ ]] ||
        die "Invalid configuration name: $CONFIG"

    cfg "configurations.$CONFIG" --format json >/dev/null ||
        die "Unknown parameter configuration: $CONFIG"
}


# ============================================================
# INCLUDE DIRECTORIES AND MACROS
# ============================================================

prepare_source_args() {

    INCLUDE_ARGS=()
    DEFINE_ARGS=()

    local directory
    local macro

    for directory in "${INCLUDE_DIRS[@]}"; do
        INCLUDE_ARGS+=("-I$directory")
    done

    for macro in "${DEFINES[@]}"; do
        DEFINE_ARGS+=("-D$macro")
    done
}


# ============================================================
# GENERATE TOOL-SPECIFIC PARAMETER ARGUMENTS
# ============================================================

parameter_args() {

    local tool="$1"
    local top="$2"
    local configuration="${3:-$CONFIG}"

    PARAM_ARGS=()

    local keys
    local key
    local value

    keys="$(cfg "configurations.$configuration" --format lines)" ||
        return 1

    [[ -n "$keys" ]] || return 0

    while IFS= read -r key; do

        [[ "$key" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] ||
            die "Invalid parameter name: $key"

        value="$(cfg "configurations.$configuration.$key")" ||
            return 1

        case "$tool" in

            iverilog)
                PARAM_ARGS+=("-P${top}.${key}=${value}")
                ;;

            verilator)
                PARAM_ARGS+=("-G${key}=${value}")
                ;;

            yosys)
                PARAM_ARGS+=("-chparam" "$key" "$value")
                ;;

            *)
                die "Unsupported parameter argument format: $tool"
                ;;

        esac

    done <<< "$keys"
}


# ============================================================
# CREATE OUTPUT DIRECTORIES
# ============================================================

prepare_dirs() {

    mkdir -p \
        "$BUILD_DIR" \
        "$REPORT_DIR" \
        "$WAVE_DIR"
}


# ============================================================
# PRINT AND EXECUTE COMMAND WITH LOGGING
# ============================================================

run_logged() {

    local logfile="$1"
    shift

    local -a status

    require_tool "$1"

    mkdir -p "$(dirname "$logfile")" || return 1

    {
        printf 'COMMAND:'
        printf ' %q' "$@"
        printf '\n\n'
    } > "$logfile" || return 1

    echo
    printf '$'
    printf ' %q' "$@"
    printf '\n\n'

    # Capture both tool and tee exit codes.
    # The conditional protects against premature set -e termination.

    if "$@" 2>&1 | tee -a "$logfile"; then
        status=("${PIPESTATUS[@]}")
    else
        status=("${PIPESTATUS[@]}")
    fi

    printf '\nTOOL EXIT CODE: %s\n' "${status[0]}" >> "$logfile"
    printf 'LOG EXIT CODE: %s\n' "${status[1]}" >> "$logfile"

    if (( status[0] != 0 )); then

        echo "ERROR: Tool execution failed."
        echo "Log: $logfile"

        return "${status[0]}"
    fi

    if (( status[1] != 0 )); then

        echo "ERROR: Log generation failed."
        return "${status[1]}"
    fi

    return 0
}


# ============================================================
# CHECK SIMULATION RESULT
# ============================================================

check_result() {

    local logfile="$1"
    local pass_marker="${2:-}"
    local fail_marker="${3:-}"
    local output

    [[ -f "$logfile" ]] ||
        die "Simulation log not found: $logfile"

    # Exclude command header and exit-code footer.
    output="$(sed '1,2d; /^TOOL EXIT CODE:/,$d' "$logfile")"

    if [[ -n "$fail_marker" ]]; then
        if grep -Fq -- "$fail_marker" <<< "$output"; then
            echo "FAIL: Failure marker detected."
            return 1
        fi
    fi

    if [[ -n "$pass_marker" ]]; then
        if ! grep -Fq -- "$pass_marker" <<< "$output"; then
            echo "FAIL: Expected PASS marker not found."
            return 1
        fi

        echo "PASS: Expected result detected."
    else
        echo "INCONCLUSIVE: No PASS marker configured."
        return 2
    fi

    return 0
}


# ============================================================
# PRINT CURRENT PROJECT CONFIGURATION
# ============================================================

print_config() {

    echo "========================================"
    echo "PROJECT CONFIGURATION"
    echo "========================================"

    echo "Design        : $DESIGN_NAME"
    echo "RTL top       : $RTL_TOP"
    echo "TB top        : $TB_TOP"
    echo "Configuration : $CONFIG"

    echo
    echo "Parameters:"

    cfg "configurations.$CONFIG" --format json || return 1

    echo
    echo "RTL files:"

    printf '  %s\n' "${RTL_FILES[@]}"

    echo
    echo "Output directories:"

    echo "Builds  : $BUILD_DIR"
    echo "Reports : $REPORT_DIR"
    echo "Waves   : $WAVE_DIR"

    echo "========================================"
}

# ============================================================
# RESET GENERATED OUTPUT DIRECTORY
# ============================================================

reset_output_dir() {

    local directory="$1"
    local resolved

    resolved="$(realpath -m -- "$directory")" || return 1

    # Only permit known generated output directories.

    case "$resolved" in

        "$PROJECT_ROOT/builds/"*|\
        "$PROJECT_ROOT/reports/"*|\
        "$PROJECT_ROOT/waves/"*)

            ;;

        *)

            die "Unsafe output directory: $resolved"

            ;;

    esac

    [[ ! -L "$directory" ]] ||
        die "Refusing to remove symbolic link: $directory"

    if [[ -d "$resolved" ]]; then

        rm -rf -- "$resolved" || return 1

    fi

    mkdir -p -- "$resolved"
}

# ============================================================
# REGRESSION
# ============================================================
regression() (
    # Preserve user-selected configuration before load_config
    REQUESTED_CONFIG="${CONFIG:-}"

    load_config


    # ============================================================
    # REGRESSION SETTINGS
    # ============================================================

    REG_TOP="$(cfg regression.top)"

    load_array REG_TB_FILES regression.sources
    load_array REG_CONFIGS regression.configurations
    load_array REG_SEEDS regression.seeds
    load_array REG_RUNTIME_ARGS regression.runtime_args

    REG_CYCLES="${CYCLES:-$(cfg regression.cycles --default 1000)}"

    REG_TIMEOUT="${TIMEOUT:-$(cfg regression.timeout --default 120)}"

    PASS_MARKER="$(cfg regression.pass_marker --default '')"
    FAIL_MARKER="$(cfg regression.fail_marker --default '')"

    SEED_ARG="$(cfg regression.seed_arg --default '')"
    CYCLES_ARG="$(cfg regression.cycles_arg --default '')"
    WAVE_ARG="$(cfg regression.wave_arg --default '')"

    WAVE_POLICY="$(cfg artifacts.waveform_policy --default always)"


    # ============================================================
    # COMMAND LINE OVERRIDES
    # ============================================================

    if [[ -n "${CONFIGS:-}" ]]; then

        read -r -a REG_CONFIGS <<< "$CONFIGS"

    elif [[ -n "$REQUESTED_CONFIG" ]]; then

        REG_CONFIGS=("$REQUESTED_CONFIG")

    fi


    if [[ -n "${SEEDS:-}" ]]; then

        read -r -a REG_SEEDS <<< "$SEEDS"

    elif [[ -n "${SEED:-}" ]]; then

        REG_SEEDS=("$SEED")

    fi


    # ============================================================
    # VALIDATE REGRESSION INPUTS
    # ============================================================

    require_tool "$IVERILOG"
    require_tool "$VVP"
    require_tool timeout

    require_files \
        "${RTL_FILES[@]}" \
        "${REG_TB_FILES[@]}" \
        "${TEST_FILES[@]}"

    [[ -n "$REG_TOP" ]] ||
        die "Regression testbench top is empty"

    (( ${#REG_TB_FILES[@]} > 0 )) ||
        die "No regression testbench files configured"

    (( ${#REG_CONFIGS[@]} > 0 )) ||
        die "No regression configurations selected"

    (( ${#REG_SEEDS[@]} > 0 )) ||
        die "No regression seeds selected"

    [[ -n "$PASS_MARKER" ]] ||
        die "Regression PASS marker is not configured"

    [[ "$REG_CYCLES" =~ ^[1-9][0-9]*$ ]] ||
        die "CYCLES must be a positive integer"

    [[ "$REG_TIMEOUT" =~ ^[1-9][0-9]*$ ]] ||
        die "TIMEOUT must be a positive integer"


    case "$WAVE_POLICY" in

        always|on_failure|never)
            ;;

        *)
            die "Invalid waveform policy: $WAVE_POLICY"
            ;;

    esac


    # Validate selected configurations

    for configuration in "${REG_CONFIGS[@]}"; do

        [[ "$configuration" =~ ^[a-zA-Z0-9_-]+$ ]] ||
            die "Invalid configuration name: $configuration"

        cfg "configurations.$configuration" \
            --format json >/dev/null ||
            die "Unknown configuration: $configuration"

    done


    # Validate seeds

    for seed in "${REG_SEEDS[@]}"; do

        [[ "$seed" =~ ^[0-9]+$ ]] ||
            die "Invalid seed: $seed"

    done


    # ============================================================
    # CREATE REGRESSION RUN DIRECTORIES
    # ============================================================

    RUN_ID="regression"

    RUN_REPORT_DIR="$REPORTS/regression"
    RUN_BUILD_DIR="$BUILDS/regression"
    RUN_WAVE_DIR="$WAVES/regression"

    reset_output_dir "$RUN_REPORT_DIR"
    reset_output_dir "$RUN_BUILD_DIR"
    reset_output_dir "$RUN_WAVE_DIR"

    SUMMARY_CSV="$RUN_REPORT_DIR/summary.csv"
    SUMMARY_LOG="$RUN_REPORT_DIR/summary.log"

    echo "configuration,seed,cycles,status,exit_code" \
        > "$SUMMARY_CSV"

    cp config.yaml "$RUN_REPORT_DIR/config.yaml"


    # ============================================================
    # RESULT COUNTERS
    # ============================================================

    passed=0
    failed=0
    timed_out=0
    blocked=0
    compile_failed=0

    total_runs=$((

        ${#REG_CONFIGS[@]} * ${#REG_SEEDS[@]}

    ))


    # ============================================================
    # DISPLAY REGRESSION SETTINGS
    # ============================================================

    {
        echo "========================================"
        echo "REGRESSION CONFIGURATION"
        echo "========================================"

        echo "Design         : $DESIGN_NAME"
        echo "Run ID         : $RUN_ID"
        echo "Testbench      : $REG_TOP"
        echo "Configurations : ${REG_CONFIGS[*]}"
        echo "Seeds          : ${REG_SEEDS[*]}"
        echo "Cycles         : $REG_CYCLES"
        echo "Timeout        : $REG_TIMEOUT seconds"
        echo "Waveform policy: $WAVE_POLICY"
        echo "Planned tests  : $total_runs"

        echo "========================================"

    } | tee "$SUMMARY_LOG"


    # ============================================================
    # EXECUTE REGRESSION
    # ============================================================

    for configuration in "${REG_CONFIGS[@]}"; do

        echo
        echo "========================================"
        echo "Configuration: $configuration"
        echo "========================================"


        # Configuration-specific directories

        CONFIG_BUILD_DIR="$RUN_BUILD_DIR/$configuration"
        CONFIG_REPORT_DIR="$RUN_REPORT_DIR/$configuration"
        CONFIG_WAVE_DIR="$RUN_WAVE_DIR/$configuration"

        mkdir -p \
            "$CONFIG_BUILD_DIR" \
            "$CONFIG_REPORT_DIR" \
            "$CONFIG_WAVE_DIR"


        EXE="$CONFIG_BUILD_DIR/${REG_TOP}.vvp"

        COMPILE_LOG="$CONFIG_REPORT_DIR/compile.log"


        # Generate parameter overrides

        parameter_args \
            iverilog \
            "$REG_TOP" \
            "$configuration"


        # Preserve selected parameters

        cfg "configurations.$configuration" \
            --format json \
            > "$CONFIG_REPORT_DIR/parameters.json"


        # ========================================================
        # COMPILE ONCE PER CONFIGURATION
        # ========================================================

        echo "Compiling configuration: $configuration"

        if run_logged "$COMPILE_LOG" \
            timeout "$REG_TIMEOUT" \
            "$IVERILOG" \
            "${IVERILOG_FLAGS[@]}" \
            "${INCLUDE_ARGS[@]}" \
            "${DEFINE_ARGS[@]}" \
            -s "$REG_TOP" \
            "${PARAM_ARGS[@]}" \
            -o "$EXE" \
            "${RTL_FILES[@]}" \
            "${REG_TB_FILES[@]}" \
            "${TEST_FILES[@]}"
        then

            echo "Compilation PASS"

        else

            compile_rc=$?

            echo "Compilation FAIL: $configuration"

            compile_failed=$((compile_failed + 1))


            # Mark all dependent simulations as BLOCKED

            for seed in "${REG_SEEDS[@]}"; do

                printf '%s,%s,%s,BLOCKED,%s\n' \
                    "$configuration" \
                    "$seed" \
                    "$REG_CYCLES" \
                    "$compile_rc" \
                    >> "$SUMMARY_CSV"

                blocked=$((blocked + 1))

            done

            continue

        fi


        # ========================================================
        # RUN ALL SELECTED SEEDS
        # ========================================================

        for seed in "${REG_SEEDS[@]}"; do

            echo
            echo "----------------------------------------"
            echo "Configuration: $configuration"
            echo "Seed         : $seed"
            echo "----------------------------------------"


            SIM_LOG="$CONFIG_REPORT_DIR/seed_${seed}.log"

            VCD="$CONFIG_WAVE_DIR/seed_${seed}.vcd"


            # Prepare simulation arguments

            SIM_ARGS=("${REG_RUNTIME_ARGS[@]}")

            if [[ -n "$SEED_ARG" ]]; then
                SIM_ARGS+=("${SEED_ARG}${seed}")
            fi

            if [[ -n "$CYCLES_ARG" ]]; then
                SIM_ARGS+=("${CYCLES_ARG}${REG_CYCLES}")
            fi

            if [[ "$WAVE_POLICY" != "never" &&
                  -n "$WAVE_ARG" ]]; then

                SIM_ARGS+=("${WAVE_ARG}${VCD}")

            fi


            STATUS="FAIL"
            EXIT_CODE=0


            # Execute simulation

            if run_logged "$SIM_LOG" \
                timeout "$REG_TIMEOUT" \
                "$VVP" \
                "${VVP_FLAGS[@]}" \
                "$EXE" \
                "${SIM_ARGS[@]}"
            then

                if check_result \
                    "$SIM_LOG" \
                    "$PASS_MARKER" \
                    "$FAIL_MARKER"
                then

                    STATUS="PASS"

                else

                    STATUS="FAIL"

                fi

            else

                EXIT_CODE=$?

                if (( EXIT_CODE == 124 )); then

                    STATUS="TIMEOUT"

                else

                    STATUS="FAIL"

                fi

            fi


            # ====================================================
            # UPDATE RESULT COUNTERS
            # ====================================================

            case "$STATUS" in

                PASS)

                    passed=$((passed + 1))

                    if [[ "$WAVE_POLICY" == "on_failure" ]]; then
                        rm -f -- "$VCD"
                    fi

                    ;;

                FAIL)

                    failed=$((failed + 1))

                    ;;

                TIMEOUT)

                    timed_out=$((timed_out + 1))

                    ;;

            esac


            # Save individual test result

            printf '%s,%s,%s,%s,%s\n' \
                "$configuration" \
                "$seed" \
                "$REG_CYCLES" \
                "$STATUS" \
                "$EXIT_CODE" \
                >> "$SUMMARY_CSV"


            echo "RESULT: $STATUS"

        done

    done


    # ============================================================
    # FINAL REGRESSION SUMMARY
    # ============================================================

    executed=$((passed + failed + timed_out))

    {
        echo
        echo "========================================"
        echo "REGRESSION SUMMARY"
        echo "========================================"

        echo "Planned tests       : $total_runs"
        echo "Executed tests      : $executed"
        echo "Passed              : $passed"
        echo "Failed              : $failed"
        echo "Timed out           : $timed_out"
        echo "Blocked             : $blocked"
        echo "Compilation failures: $compile_failed"

        echo
        echo "Reports   : $RUN_REPORT_DIR"
        echo "Builds    : $RUN_BUILD_DIR"
        echo "Waveforms : $RUN_WAVE_DIR"
        echo "CSV       : $SUMMARY_CSV"

        echo "========================================"

    } | tee -a "$SUMMARY_LOG"


    # ============================================================
    # FINAL EXIT STATUS
    # ============================================================

    if (( failed > 0 ||
          timed_out > 0 ||
          blocked > 0 ||
          compile_failed > 0 ))
    then

        echo "REGRESSION FAILED" | tee -a "$SUMMARY_LOG"

        exit 1

    fi

    echo "ALL REGRESSION TESTS PASSED" | tee -a "$SUMMARY_LOG"

    exit 0
)


# ============================================================
# COVERAGE
# ============================================================
coverage() (
    REQUESTED_CONFIG="${CONFIG:-}"

    load_config


    # ============================================================
    # COVERAGE CONFIGURATION
    # ============================================================

    # Use regression testbench by default.
    COV_TOP="$(cfg coverage.top --default '')"

    if [[ -z "$COV_TOP" ]]; then
        COV_TOP="$(cfg regression.top)"
    fi

    load_array COV_TB_FILES coverage.sources

    if (( ${#COV_TB_FILES[@]} == 0 )); then
        load_array COV_TB_FILES regression.sources
    fi

    load_array COV_CONFIGS coverage.configurations
    load_array COV_SEEDS coverage.seeds
    load_array COV_FLAGS coverage.flags
    load_array COV_CONTROL_FILES coverage.control_files
    load_array COV_RUNTIME_ARGS coverage.runtime_args

    COV_CYCLES="${CYCLES:-$(cfg coverage.cycles --default 1000)}"

    COV_TIMEOUT="${TIMEOUT:-$(cfg coverage.timeout --default 600)}"

    MERGE="$(cfg coverage.merge --default true)"

    COVERAGE_TOOL="$(cfg tools.verilator_coverage.executable \
        --default verilator_coverage)"

    WAVE_POLICY="$(cfg artifacts.waveform_policy --default always)"


    # ============================================================
    # TESTBENCH SETTINGS
    # ============================================================

    PASS_MARKER="$(cfg coverage.pass_marker --default '')"
    FAIL_MARKER="$(cfg coverage.fail_marker --default '')"

    SEED_ARG="$(cfg coverage.seed_arg --default '')"
    CYCLES_ARG="$(cfg coverage.cycles_arg --default '')"
    WAVE_ARG="$(cfg coverage.wave_arg --default '')"


    # Fall back to regression settings.

    if [[ -z "$PASS_MARKER" ]]; then
        PASS_MARKER="$(cfg regression.pass_marker --default '')"
    fi

    if [[ -z "$FAIL_MARKER" ]]; then
        FAIL_MARKER="$(cfg regression.fail_marker --default '')"
    fi

    if [[ -z "$SEED_ARG" ]]; then
        SEED_ARG="$(cfg regression.seed_arg --default '')"
    fi

    if [[ -z "$CYCLES_ARG" ]]; then
        CYCLES_ARG="$(cfg regression.cycles_arg --default '')"
    fi

    if [[ -z "$WAVE_ARG" ]]; then
        WAVE_ARG="$(cfg regression.wave_arg --default '')"
    fi

    if (( ${#COV_RUNTIME_ARGS[@]} == 0 )); then
        load_array COV_RUNTIME_ARGS regression.runtime_args
    fi


    # ============================================================
    # COMMAND LINE OVERRIDES
    # ============================================================

    if [[ -n "${CONFIGS:-}" ]]; then

        read -r -a COV_CONFIGS <<< "$CONFIGS"

    elif [[ -n "$REQUESTED_CONFIG" ]]; then

        COV_CONFIGS=("$REQUESTED_CONFIG")

    elif (( ${#COV_CONFIGS[@]} == 0 )); then

        COV_CONFIGS=("$CONFIG")

    fi


    if [[ -n "${SEEDS:-}" ]]; then

        read -r -a COV_SEEDS <<< "$SEEDS"

    elif [[ -n "${SEED:-}" ]]; then

        COV_SEEDS=("$SEED")

    elif (( ${#COV_SEEDS[@]} == 0 )); then

        load_array COV_SEEDS regression.seeds

    fi


    # ============================================================
    # VALIDATE INPUTS
    # ============================================================

    require_tool "$VERILATOR"
    require_tool "$COVERAGE_TOOL"
    require_tool g++
    require_tool make
    require_tool timeout

    require_files \
        "${RTL_FILES[@]}" \
        "${COV_TB_FILES[@]}" \
        "${TEST_FILES[@]}" \
        "${COV_CONTROL_FILES[@]}"

    [[ -n "$COV_TOP" ]] ||
        die "Coverage testbench top is empty"

    (( ${#COV_TB_FILES[@]} > 0 )) ||
        die "No coverage testbench files configured"

    (( ${#COV_CONFIGS[@]} > 0 )) ||
        die "No coverage configurations selected"

    (( ${#COV_SEEDS[@]} > 0 )) ||
        die "No coverage seeds selected"

    [[ -n "$PASS_MARKER" ]] ||
        die "Coverage PASS marker not configured"

    [[ "$COV_CYCLES" =~ ^[1-9][0-9]*$ ]] ||
        die "CYCLES must be a positive integer"

    [[ "$COV_TIMEOUT" =~ ^[1-9][0-9]*$ ]] ||
        die "TIMEOUT must be a positive integer"

    case "$MERGE" in
        true|false) ;;
        *) die "coverage.merge must be true or false" ;;
    esac

    case "$WAVE_POLICY" in
        always|on_failure|never) ;;
        *) die "Invalid waveform policy: $WAVE_POLICY" ;;
    esac


    # Validate configurations.

    declare -A SEEN_CONFIGS=()

    for configuration in "${COV_CONFIGS[@]}"; do

        [[ "$configuration" =~ ^[a-zA-Z0-9_-]+$ ]] ||
            die "Invalid configuration: $configuration"

        cfg "configurations.$configuration" \
            --format json >/dev/null ||
            die "Unknown configuration: $configuration"

        [[ -z "${SEEN_CONFIGS[$configuration]:-}" ]] ||
            die "Duplicate configuration: $configuration"

        SEEN_CONFIGS[$configuration]=1

    done


    # Validate seeds.

    declare -A SEEN_SEEDS=()

    for seed in "${COV_SEEDS[@]}"; do

        [[ "$seed" =~ ^[0-9]+$ ]] ||
            die "Invalid seed: $seed"

        [[ -z "${SEEN_SEEDS[$seed]:-}" ]] ||
            die "Duplicate seed: $seed"

        SEEN_SEEDS[$seed]=1

    done


    # Default Verilator flags.

    if (( ${#COV_FLAGS[@]} == 0 )); then

        COV_FLAGS=(
            --timing
            --trace
            --coverage
        )

    fi


    # ============================================================
    # CREATE UNIQUE RUN DIRECTORIES
    # ============================================================

    RUN_ID="coverage"

    RUN_REPORT_DIR="$REPORTS/code_coverage"
    RUN_BUILD_DIR="$BUILDS/code_coverage"
    RUN_WAVE_DIR="$WAVES/code_coverage"

    reset_output_dir "$RUN_REPORT_DIR"
    reset_output_dir "$RUN_BUILD_DIR"
    reset_output_dir "$RUN_WAVE_DIR"

    SUMMARY_CSV="$RUN_REPORT_DIR/summary.csv"
    SUMMARY_LOG="$RUN_REPORT_DIR/summary.log"

    echo "configuration,seed,cycles,status,exit_code" \
        > "$SUMMARY_CSV"

    cp config.yaml "$RUN_REPORT_DIR/config.yaml"


    # ============================================================
    # RESULT COUNTERS
    # ============================================================

    passed=0
    failed=0
    timed_out=0
    blocked=0
    compile_failed=0
    report_failed=0

    total_runs=$((
        ${#COV_CONFIGS[@]} * ${#COV_SEEDS[@]}
    ))


    # ============================================================
    # DISPLAY SETTINGS
    # ============================================================

    {
        echo "========================================"
        echo "CODE COVERAGE CONFIGURATION"
        echo "========================================"

        echo "Design         : $DESIGN_NAME"
        echo "Run ID         : $RUN_ID"
        echo "Testbench      : $COV_TOP"
        echo "Configurations : ${COV_CONFIGS[*]}"
        echo "Seeds          : ${COV_SEEDS[*]}"
        echo "Cycles         : $COV_CYCLES"
        echo "Timeout        : $COV_TIMEOUT seconds"
        echo "Merge coverage : $MERGE"
        echo "Planned runs   : $total_runs"

        echo "========================================"

    } | tee "$SUMMARY_LOG"


    # ============================================================
    # COVERAGE REPORT GENERATION
    # ============================================================

    generate_coverage_report() {

        local database="$1"
        local outdir="$2"

        mkdir -p "$outdir/annotated" || return 1

        # Generate annotated RTL.

        run_logged "$outdir/annotate.log" \
            "$COVERAGE_TOOL" \
            --annotate "$outdir/annotated" \
            --annotate-all \
            --annotate-points \
            --annotate-min 1 \
            "$database" || return 1


        # Generate numerical coverage summary.
        # Retain fallback for older Verilator releases.

        if ! run_logged "$outdir/coverage_summary.log" \
            "$COVERAGE_TOOL" \
            --report summary \
            "$database"
        then

            mv "$outdir/coverage_summary.log" \
               "$outdir/coverage_summary_unsupported.log" ||
                return 1

            run_logged "$outdir/coverage_summary.log" \
                "$COVERAGE_TOOL" \
                "$database" || return 1

        fi


        # Export LCOV-compatible coverage information.

        run_logged "$outdir/lcov.log" \
            "$COVERAGE_TOOL" \
            --write-info "$outdir/coverage.info" \
            "$database" || return 1

        return 0
    }


    # ============================================================
    # COVERAGE EXECUTION
    # ============================================================

    for configuration in "${COV_CONFIGS[@]}"; do

        echo
        echo "========================================"
        echo "Configuration: $configuration"
        echo "========================================"

        CONFIG_BUILD_DIR="$RUN_BUILD_DIR/$configuration"
        CONFIG_REPORT_DIR="$RUN_REPORT_DIR/$configuration"
        CONFIG_WAVE_DIR="$RUN_WAVE_DIR/$configuration"

        mkdir -p \
            "$CONFIG_BUILD_DIR" \
            "$CONFIG_REPORT_DIR" \
            "$CONFIG_WAVE_DIR"

        EXE="$CONFIG_BUILD_DIR/V${COV_TOP}"

        COMPILE_LOG="$CONFIG_REPORT_DIR/compile.log"

        COVERAGE_DATABASES=()

        parameter_args verilator "$COV_TOP" "$configuration"

        cfg "configurations.$configuration" \
            --format json \
            > "$CONFIG_REPORT_DIR/parameters.json"


        # ========================================================
        # BUILD COVERAGE-INSTRUMENTED SIMULATOR
        # ========================================================

        echo "Building coverage-instrumented simulator..."

        if run_logged "$COMPILE_LOG" \
            timeout "$COV_TIMEOUT" \
            "$VERILATOR" \
            --binary \
            "${COV_FLAGS[@]}" \
            --top-module "$COV_TOP" \
            --Mdir "$CONFIG_BUILD_DIR" \
            "${PARAM_ARGS[@]}" \
            "${INCLUDE_ARGS[@]}" \
            "${DEFINE_ARGS[@]}" \
            "${COV_CONTROL_FILES[@]}" \
            "${RTL_FILES[@]}" \
            "${COV_TB_FILES[@]}" \
            "${TEST_FILES[@]}"
        then

            echo "Compilation PASS"

        else

            compile_rc=$?

            compile_failed=$((compile_failed + 1))

            for seed in "${COV_SEEDS[@]}"; do

                printf '%s,%s,%s,BLOCKED,%s\n' \
                    "$configuration" \
                    "$seed" \
                    "$COV_CYCLES" \
                    "$compile_rc" \
                    >> "$SUMMARY_CSV"

                blocked=$((blocked + 1))

            done

            continue

        fi


        # ========================================================
        # EXECUTE ALL SEEDS
        # ========================================================

        for seed in "${COV_SEEDS[@]}"; do

            echo
            echo "Running $configuration | Seed=$seed"

            SEED_DIR="$CONFIG_REPORT_DIR/seed_${seed}"

            mkdir -p "$SEED_DIR"

            SIM_LOG="$SEED_DIR/simulation.log"

            COVERAGE_DAT="$SEED_DIR/coverage.dat"

            VCD="$CONFIG_WAVE_DIR/seed_${seed}.vcd"


            # Prepare runtime arguments.

            SIM_ARGS=("${COV_RUNTIME_ARGS[@]}")

            if [[ -n "$SEED_ARG" ]]; then
                SIM_ARGS+=("${SEED_ARG}${seed}")
            fi

            if [[ -n "$CYCLES_ARG" ]]; then
                SIM_ARGS+=("${CYCLES_ARG}${COV_CYCLES}")
            fi

            if [[ "$WAVE_POLICY" != "never" &&
                  -n "$WAVE_ARG" ]]; then

                SIM_ARGS+=("${WAVE_ARG}${VCD}")

            fi

            SIM_ARGS+=(
                "+verilator+coverage+file+$COVERAGE_DAT"
            )


            # Avoid using stale coverage data.

            rm -f -- "$COVERAGE_DAT"

            STATUS="FAIL"
            EXIT_CODE=0


            # Execute coverage simulation.

            if run_logged "$SIM_LOG" \
                timeout "$COV_TIMEOUT" \
                "$EXE" \
                "${SIM_ARGS[@]}"
            then

                if check_result \
                    "$SIM_LOG" \
                    "$PASS_MARKER" \
                    "$FAIL_MARKER"
                then

                    if [[ -s "$COVERAGE_DAT" ]]; then

                        STATUS="PASS"

                    else

                        echo "ERROR: Coverage database missing"

                    fi

                fi

            else

                EXIT_CODE=$?

                if (( EXIT_CODE == 124 )); then
                    STATUS="TIMEOUT"
                fi

            fi


            # ====================================================
            # PROCESS SIMULATION RESULT
            # ====================================================

            case "$STATUS" in

                PASS)

                    passed=$((passed + 1))

                    COVERAGE_DATABASES+=("$COVERAGE_DAT")

                    if ! generate_coverage_report \
                        "$COVERAGE_DAT" \
                        "$SEED_DIR"
                    then

                        report_failed=$((report_failed + 1))

                        echo "ERROR: Coverage report generation failed"

                    fi

                    if [[ "$WAVE_POLICY" == "on_failure" ]]; then
                        rm -f -- "$VCD"
                    fi

                    ;;

                FAIL)

                    failed=$((failed + 1))

                    ;;

                TIMEOUT)

                    timed_out=$((timed_out + 1))

                    ;;

            esac


            # Record individual result.

            printf '%s,%s,%s,%s,%s\n' \
                "$configuration" \
                "$seed" \
                "$COV_CYCLES" \
                "$STATUS" \
                "$EXIT_CODE" \
                >> "$SUMMARY_CSV"

            echo "RESULT: $STATUS"

        done


        # ========================================================
        # MERGE COVERAGE DATABASES
        # ========================================================

        if [[ "$MERGE" == "true" ]] &&
           (( ${#COVERAGE_DATABASES[@]} > 0 ))
        then

            MERGED_DIR="$CONFIG_REPORT_DIR/merged"

            MERGED_DAT="$MERGED_DIR/coverage.dat"

            mkdir -p "$MERGED_DIR"

            printf '%s\n' "${COVERAGE_DATABASES[@]}" \
                > "$MERGED_DIR/included_databases.txt"

            echo
            echo "Merging coverage for $configuration"

            if run_logged "$MERGED_DIR/merge.log" \
                "$COVERAGE_TOOL" \
                --write "$MERGED_DAT" \
                "${COVERAGE_DATABASES[@]}"
            then

                if [[ -s "$MERGED_DAT" ]] &&
                   generate_coverage_report \
                       "$MERGED_DAT" \
                       "$MERGED_DIR"
                then

                    echo "Merged coverage report generated"

                else

                    report_failed=$((report_failed + 1))

                fi

            else

                report_failed=$((report_failed + 1))

            fi

        fi

    done


    # ============================================================
    # FINAL COVERAGE SUMMARY
    # ============================================================

    {
        echo
        echo "========================================"
        echo "CODE COVERAGE SUMMARY"
        echo "========================================"

        echo "Planned runs         : $total_runs"
        echo "Passed simulations   : $passed"
        echo "Failed simulations   : $failed"
        echo "Timed out            : $timed_out"
        echo "Blocked simulations  : $blocked"
        echo "Compilation failures : $compile_failed"
        echo "Report failures      : $report_failed"

        echo
        echo "Reports   : $RUN_REPORT_DIR"
        echo "Builds    : $RUN_BUILD_DIR"
        echo "Waveforms : $RUN_WAVE_DIR"
        echo "CSV       : $SUMMARY_CSV"

        echo "========================================"

    } | tee -a "$SUMMARY_LOG"


    # ============================================================
    # FINAL EXIT STATUS
    # ============================================================

    if (( failed > 0 ||
          timed_out > 0 ||
          blocked > 0 ||
          compile_failed > 0 ||
          report_failed > 0 ))
    then

        echo "CODE COVERAGE FLOW FAILED" | tee -a "$SUMMARY_LOG"

        exit 1

    fi

    echo "CODE COVERAGE FLOW PASSED" | tee -a "$SUMMARY_LOG"

    exit 0
)


# ============================================================
# FAULT_INJECTION
# ============================================================
fault_injection() (
    REQUESTED_CONFIG="${CONFIG:-}"

    load_config


    # ============================================================
    # CHECK WHETHER FAULT INJECTION IS ENABLED
    # ============================================================

    ENABLED="$(cfg fault_injection.enabled --default false)"

    case "$ENABLED" in

        false)
            echo "SKIPPED: Fault injection is disabled"
            exit 0
            ;;

        true)
            ;;

        *)
            die "fault_injection.enabled must be true or false"
            ;;

    esac


    # ============================================================
    # LOAD FAULT CONFIGURATION
    # ============================================================

    load_array FAULT_CASES fault_injection.cases

    FAULT_TIMEOUT="${TIMEOUT:-$(cfg fault_injection.timeout --default 120)}"

    if (( ${#FAULT_CASES[@]} == 0 )); then

        die "Fault injection enabled but no fault cases configured"

    fi

    [[ "$FAULT_TIMEOUT" =~ ^[1-9][0-9]*$ ]] ||
        die "TIMEOUT must be a positive integer"

    require_tool "$IVERILOG"
    require_tool "$VVP"
    require_tool timeout

    require_files "${RTL_FILES[@]}"


    # ============================================================
    # CREATE UNIQUE RUN DIRECTORIES
    # ============================================================

    RUN_ID="fault_injection"

    RUN_REPORT_DIR="$REPORTS/fault_injection"
    RUN_BUILD_DIR="$BUILDS/fault_injection"
    RUN_WAVE_DIR="$WAVES/fault_injection"

    reset_output_dir "$RUN_REPORT_DIR"
    reset_output_dir "$RUN_BUILD_DIR"
    reset_output_dir "$RUN_WAVE_DIR"

    SUMMARY_CSV="$RUN_REPORT_DIR/summary.csv"
    SUMMARY_LOG="$RUN_REPORT_DIR/summary.log"

    echo "fault,configuration,status,exit_code" \
        > "$SUMMARY_CSV"

    cp config.yaml "$RUN_REPORT_DIR/config.yaml"


    # ============================================================
    # RESULT COUNTERS
    # ============================================================

    detected=0
    undetected=0
    inconclusive=0
    timed_out=0


    # ============================================================
    # DISPLAY SETTINGS
    # ============================================================

    {
        echo "========================================"
        echo "FAULT INJECTION CONFIGURATION"
        echo "========================================"

        echo "Design      : $DESIGN_NAME"
        echo "Run ID      : $RUN_ID"
        echo "Fault cases : ${#FAULT_CASES[@]}"
        echo "Timeout     : $FAULT_TIMEOUT seconds"

        echo "========================================"

    } | tee "$SUMMARY_LOG"


    # ============================================================
    # EXECUTE ALL FAULT CASES
    # ============================================================

    for fault_name in "${FAULT_CASES[@]}"; do

        echo
        echo "========================================"
        echo "Fault: $fault_name"
        echo "========================================"

        [[ "$fault_name" =~ ^[a-zA-Z0-9_-]+$ ]] ||
            die "Invalid fault name: $fault_name"

        PREFIX="fault_injection.cases.$fault_name"


        # ========================================================
        # LOAD FAULT-SPECIFIC SETTINGS
        # ========================================================

        FAULT_CONFIG="$(
            cfg "$PREFIX.configuration" --default "$CONFIG"
        )"

        if [[ -n "$REQUESTED_CONFIG" ]]; then
            FAULT_CONFIG="$REQUESTED_CONFIG"
        fi

        [[ "$FAULT_CONFIG" =~ ^[a-zA-Z0-9_-]+$ ]] ||
            die "Invalid configuration: $FAULT_CONFIG"

        FAULT_TOP="$(
            cfg "$PREFIX.top" --default "$TB_TOP"
        )"

        EXPECTED_ERROR="$(
            cfg "$PREFIX.expected_error"
        )"

        EXPECTED_EXIT="$(
            cfg "$PREFIX.expected_exit" --default nonzero
        )"

        BASELINE_PASS="$(
            cfg "$PREFIX.baseline_pass_marker" --default ''
        )"

        WAVE_ARG="$(
            cfg "$PREFIX.wave_arg" --default ''
        )"


        # Load source files and runtime arguments.

        load_array FAULT_RTL "$PREFIX.rtl"
        load_array FAULT_TB "$PREFIX.sources"
        load_array FAULT_DEFINES "$PREFIX.defines"
        load_array FAULT_RUNTIME_ARGS "$PREFIX.runtime_args"


        # Use original RTL if no replacement RTL is supplied.

        if (( ${#FAULT_RTL[@]} == 0 )); then
            FAULT_RTL=("${RTL_FILES[@]}")
        fi


        # Use default testbench if no separate TB is supplied.

        if (( ${#FAULT_TB[@]} == 0 )); then
            FAULT_TB=("${TB_FILES[@]}")
        fi


        # ========================================================
        # VALIDATE FAULT CONFIGURATION
        # ========================================================

        [[ -n "$FAULT_TOP" ]] ||
            die "Missing testbench top for $fault_name"

        [[ -n "$EXPECTED_ERROR" ]] ||
            die "Missing expected error for $fault_name"

        [[ -n "$BASELINE_PASS" ]] ||
            die "Missing baseline PASS marker for $fault_name"

        (( ${#FAULT_TB[@]} > 0 )) ||
            die "Missing testbench sources for $fault_name"

        case "$EXPECTED_EXIT" in

            nonzero|zero|any)
                ;;

            *)
                die "Invalid expected_exit: $EXPECTED_EXIT"
                ;;

        esac

        require_files \
            "${FAULT_RTL[@]}" \
            "${FAULT_TB[@]}" \
            "${TEST_FILES[@]}"

        parameter_args \
            iverilog \
            "$FAULT_TOP" \
            "$FAULT_CONFIG"


        # ========================================================
        # PREPARE FAULT-SPECIFIC MACROS
        # ========================================================

        FAULT_DEFINE_ARGS=("${DEFINE_ARGS[@]}")

        for macro in "${FAULT_DEFINES[@]}"; do

            FAULT_DEFINE_ARGS+=("-D$macro")

        done


        # ========================================================
        # CREATE OUTPUT DIRECTORIES
        # ========================================================

        CASE_REPORT_DIR="$RUN_REPORT_DIR/$fault_name"
        CASE_BUILD_DIR="$RUN_BUILD_DIR/$fault_name"
        CASE_WAVE_DIR="$RUN_WAVE_DIR/$fault_name"

        mkdir -p \
            "$CASE_REPORT_DIR" \
            "$CASE_BUILD_DIR" \
            "$CASE_WAVE_DIR"

        BASELINE_EXE="$CASE_BUILD_DIR/baseline.vvp"
        FAULT_EXE="$CASE_BUILD_DIR/faulty.vvp"

        BASELINE_COMPILE_LOG="$CASE_REPORT_DIR/baseline_compile.log"
        BASELINE_SIM_LOG="$CASE_REPORT_DIR/baseline_simulation.log"

        FAULT_COMPILE_LOG="$CASE_REPORT_DIR/fault_compile.log"
        FAULT_SIM_LOG="$CASE_REPORT_DIR/fault_simulation.log"

        BASELINE_VCD="$CASE_WAVE_DIR/baseline.vcd"
        FAULT_VCD="$CASE_WAVE_DIR/faulty.vcd"

        cfg "configurations.$FAULT_CONFIG" \
            --format json \
            > "$CASE_REPORT_DIR/parameters.json"

        STATUS="INCONCLUSIVE"
        EXIT_CODE="NA"


        # ========================================================
        # BASELINE: COMPILE CORRECT RTL
        # ========================================================

        echo "Compiling original RTL..."

        if run_logged "$BASELINE_COMPILE_LOG" \
            timeout "$FAULT_TIMEOUT" \
            "$IVERILOG" \
            "${IVERILOG_FLAGS[@]}" \
            "${INCLUDE_ARGS[@]}" \
            "${DEFINE_ARGS[@]}" \
            -s "$FAULT_TOP" \
            "${PARAM_ARGS[@]}" \
            -o "$BASELINE_EXE" \
            "${RTL_FILES[@]}" \
            "${FAULT_TB[@]}" \
            "${TEST_FILES[@]}"
        then

            echo "Baseline compilation PASS"

        else

            EXIT_CODE=$?

            echo "INCONCLUSIVE: Baseline compilation failed"

            inconclusive=$((inconclusive + 1))

            printf '%s,%s,INCONCLUSIVE,%s\n' \
                "$fault_name" "$FAULT_CONFIG" "$EXIT_CODE" \
                >> "$SUMMARY_CSV"

            continue

        fi


        # ========================================================
        # BASELINE: SIMULATE CORRECT RTL
        # ========================================================

        BASELINE_ARGS=("${FAULT_RUNTIME_ARGS[@]}")

        if [[ -n "$WAVE_ARG" ]]; then
            BASELINE_ARGS+=("${WAVE_ARG}${BASELINE_VCD}")
        fi

        if run_logged "$BASELINE_SIM_LOG" \
            timeout "$FAULT_TIMEOUT" \
            "$VVP" \
            "${VVP_FLAGS[@]}" \
            "$BASELINE_EXE" \
            "${BASELINE_ARGS[@]}"
        then

            if check_result \
                "$BASELINE_SIM_LOG" \
                "$BASELINE_PASS" \
                "$EXPECTED_ERROR"
            then

                echo "Baseline verification PASS"

            else

                echo "INCONCLUSIVE: Baseline verification failed"

                inconclusive=$((inconclusive + 1))

                printf '%s,%s,INCONCLUSIVE,0\n' \
                    "$fault_name" "$FAULT_CONFIG" \
                    >> "$SUMMARY_CSV"

                continue

            fi

        else

            EXIT_CODE=$?

            echo "INCONCLUSIVE: Baseline simulation failed"

            inconclusive=$((inconclusive + 1))

            printf '%s,%s,INCONCLUSIVE,%s\n' \
                "$fault_name" "$FAULT_CONFIG" "$EXIT_CODE" \
                >> "$SUMMARY_CSV"

            continue

        fi


        # ========================================================
        # COMPILE FAULTY RTL
        # ========================================================

        echo "Compiling faulty RTL..."

        if run_logged "$FAULT_COMPILE_LOG" \
            timeout "$FAULT_TIMEOUT" \
            "$IVERILOG" \
            "${IVERILOG_FLAGS[@]}" \
            "${INCLUDE_ARGS[@]}" \
            "${FAULT_DEFINE_ARGS[@]}" \
            -s "$FAULT_TOP" \
            "${PARAM_ARGS[@]}" \
            -o "$FAULT_EXE" \
            "${FAULT_RTL[@]}" \
            "${FAULT_TB[@]}" \
            "${TEST_FILES[@]}"
        then

            echo "Faulty RTL compilation PASS"

        else

            EXIT_CODE=$?

            echo "INCONCLUSIVE: Faulty RTL compilation failed"

            inconclusive=$((inconclusive + 1))

            printf '%s,%s,INCONCLUSIVE,%s\n' \
                "$fault_name" "$FAULT_CONFIG" "$EXIT_CODE" \
                >> "$SUMMARY_CSV"

            continue

        fi


        # ========================================================
        # SIMULATE FAULTY RTL
        # ========================================================

        FAULT_ARGS=("${FAULT_RUNTIME_ARGS[@]}")

        if [[ -n "$WAVE_ARG" ]]; then
            FAULT_ARGS+=("${WAVE_ARG}${FAULT_VCD}")
        fi

        EXIT_CODE=0

        if run_logged "$FAULT_SIM_LOG" \
            timeout "$FAULT_TIMEOUT" \
            "$VVP" \
            "${VVP_FLAGS[@]}" \
            "$FAULT_EXE" \
            "${FAULT_ARGS[@]}"
        then

            EXIT_CODE=0

        else

            EXIT_CODE=$?

        fi


        # ========================================================
        # CHECK EXPECTED FAULT DETECTION
        # ========================================================

        if (( EXIT_CODE == 124 )); then

            STATUS="TIMEOUT"

        elif (( EXIT_CODE == 125 ||
                EXIT_CODE == 126 ||
                EXIT_CODE == 127 ||
                EXIT_CODE >= 128 ))
        then

            STATUS="INCONCLUSIVE"

        else

            EXIT_MATCH=false

            case "$EXPECTED_EXIT" in

                nonzero)

                    if (( EXIT_CODE != 0 )); then
                        EXIT_MATCH=true
                    fi

                    ;;

                zero)

                    if (( EXIT_CODE == 0 )); then
                        EXIT_MATCH=true
                    fi

                    ;;

                any)

                    EXIT_MATCH=true

                    ;;

            esac


            if [[ "$EXIT_MATCH" == "true" ]] &&
               tail -n +3 "$FAULT_SIM_LOG" |
                   grep -F -- "$EXPECTED_ERROR" >/dev/null
            then

                STATUS="DETECTED"

            elif (( EXIT_CODE == 0 )) &&
                 tail -n +3 "$FAULT_SIM_LOG" |
                     grep -F -- "$BASELINE_PASS" >/dev/null
            then

                STATUS="UNDETECTED"

            else

                STATUS="INCONCLUSIVE"

            fi

        fi


        # ========================================================
        # UPDATE COUNTERS
        # ========================================================

        case "$STATUS" in

            DETECTED)

                detected=$((detected + 1))

                echo "PASS: Expected fault detected"

                ;;

            UNDETECTED)

                undetected=$((undetected + 1))

                echo "FAIL: Testbench did not detect the fault"

                ;;

            INCONCLUSIVE)

                inconclusive=$((inconclusive + 1))

                echo "INCONCLUSIVE: Unexpected simulation behaviour"

                ;;

            TIMEOUT)

                timed_out=$((timed_out + 1))

                echo "TIMEOUT: Fault simulation exceeded time limit"

                ;;

        esac


        # Record individual fault result.

        printf '%s,%s,%s,%s\n' \
            "$fault_name" \
            "$FAULT_CONFIG" \
            "$STATUS" \
            "$EXIT_CODE" \
            >> "$SUMMARY_CSV"

    done


    # ============================================================
    # FINAL SUMMARY
    # ============================================================

    {
        echo
        echo "========================================"
        echo "FAULT INJECTION SUMMARY"
        echo "========================================"

        echo "Total faults : ${#FAULT_CASES[@]}"
        echo "Detected     : $detected"
        echo "Undetected   : $undetected"
        echo "Inconclusive : $inconclusive"
        echo "Timed out    : $timed_out"

        echo
        echo "Reports   : $RUN_REPORT_DIR"
        echo "Builds    : $RUN_BUILD_DIR"
        echo "Waveforms : $RUN_WAVE_DIR"
        echo "CSV       : $SUMMARY_CSV"

        echo "========================================"

    } | tee -a "$SUMMARY_LOG"


    # ============================================================
    # FINAL EXIT STATUS
    # ============================================================

    if (( undetected > 0 ||
          inconclusive > 0 ||
          timed_out > 0 ))
    then

        echo "FAULT INJECTION TESTING FAILED" |
            tee -a "$SUMMARY_LOG"

        exit 1

    fi

    echo "ALL CONFIGURED FAULTS DETECTED" |
        tee -a "$SUMMARY_LOG"

    exit 0
)


# ============================================================
# RUN_HELP
# ============================================================
run_help() (
    echo "================================================"
    echo "          RTL / EDA AUTOMATION FLOW"
    echo "================================================"
    echo ""
    echo "Environment:"
    echo "  make doctor          Check tool availability"
    echo "  make versions        Display tool versions"
    echo "  make validate        Display project configuration"
    echo ""
    echo "RTL Design:"
    echo "  make elaborate       RTL elaboration"
    echo "  make lint            Run both lint tools"
    echo "  make lint-verible    Verible lint"
    echo "  make lint-verilator  Verilator lint"
    echo ""
    echo "Verification:"
    echo "  make compile         Compile RTL and TB"
    echo "  make sim             Directed simulation"
    echo "  make regression      Seeded regression"
    echo "  make code-coverage   Code coverage"
    echo "  make negative        Invalid parameter testing"
    echo "  make fault-injection Fault injection"
    echo "  make wave            Open waveform"
    echo ""
    echo "Synthesis:"
    echo "  make synth           Generic synthesis"
    echo "  make synth-tech      Technology mapping"
    echo "  make schematic       Mapped schematic"
    echo ""
    echo "Physical Design:"
    echo "  make physical        RTL-to-GDSII"
    echo "  make layout          Open physical design layout"
    echo "  make klayout         Open GDSII layout"
    echo ""
    echo "Reporting:"
    echo "  make report          Generate execution report"
    echo "  make dashboard       Generate physical dashboard"
    echo ""
    echo "Combined Flow:"
    echo "  make all             Front-end checks"
    echo "  make full            Extended RTL-to-GDSII flow"
    echo "  make clean           Remove compiled builds"
    echo ""
    echo "Options:"
    echo "  CONFIG=<configuration>"
    echo "  CONFIGS=\"<configuration list>\""
    echo "  SEED=<seed>"
    echo "  SEEDS=\"<seed list>\""
    echo "  CYCLES=<cycles>"
    echo "  TIMEOUT=<seconds>"
    echo "  RUN=<physical design run directory>"
    echo "  STAGE=<physical design stage>"
    echo "  WAVE=<waveform path>"
    echo "================================================"
)


# ============================================================
# RUN_DOCTOR
# ============================================================
run_doctor() (
    load_config
    echo "========================================"
    echo "EDA TOOL AVAILABILITY"
    echo "========================================"
    for tool in \
        "$PYTHON" \
        make \
        "$IVERILOG" \
        "$VVP" \
        "$VERILATOR" \
        "$VERIBLE" \
        "$YOSYS" \
        "$GTKWAVE" \
        "$DOT" \
        "$OPENLANE" \
        verilator_coverage \
        openroad \
        magic \
        klayout \
        netgen \
        docker \
        g++ \
        timeout
    do
        printf '%-28s' "$tool"
        command -v "$tool" || echo "NOT FOUND"
    done
)


# ============================================================
# RUN_VERSIONS
# ============================================================
run_versions() (
    load_config
    mkdir -p "$REPORTS/ENV"
    {
        date -Is
        uname -a
        "$PYTHON" --version
        make --version
        "$IVERILOG" -V
        "$VERILATOR" --version
        "$VERIBLE" --version
        "$YOSYS" -V
        if command -v "$OPENLANE" >/dev/null; then
            "$OPENLANE" --version
        else
            echo "OpenLane: NOT FOUND"
        fi
    } 2>&1 | tee "$REPORTS/ENV/versions.log"
)


# ============================================================
# RUN_VALIDATE
# ============================================================
run_validate() (
    load_config
    require_files "${RTL_FILES[@]}"
    print_config
)


# ============================================================
# RUN_ELABORATE
# ============================================================
run_elaborate() (
    load_config
    require_files "${RTL_FILES[@]}"
    parameter_args iverilog "$RTL_TOP"
    OUT="$REPORTS/elaboration/$CONFIG"
    mkdir -p "$OUT"
    run_logged "$OUT/elaboration.log" \
        "$IVERILOG" \
        "${IVERILOG_FLAGS[@]}" \
        "${INCLUDE_ARGS[@]}" \
        "${DEFINE_ARGS[@]}" \
        -s "$RTL_TOP" \
        -t null \
        -v \
        -N "$OUT/${RTL_TOP}_elab.net" \
        "${PARAM_ARGS[@]}" \
        "${RTL_FILES[@]}"
)


# ============================================================
# RUN_LINT_VERIBLE
# ============================================================
run_lint_verible() (
    load_config
    require_files "${RTL_FILES[@]}"
    OUT="$REPORTS/lint/$CONFIG"
    mkdir -p "$OUT"
    RULE_ARGS=()
    if [[ -n "$VERIBLE_RULES" ]]; then
        require_files "$VERIBLE_RULES"
        RULE_ARGS+=("--rules_config=$VERIBLE_RULES")
    fi
    run_logged "$OUT/verible.log" \
        "$VERIBLE" \
        "${VERIBLE_FLAGS[@]}" \
        "${RULE_ARGS[@]}" \
        "${RTL_FILES[@]}"
)


# ============================================================
# RUN_LINT_VERILATOR
# ============================================================
run_lint_verilator() (
    load_config
    require_files "${RTL_FILES[@]}"
    parameter_args verilator "$RTL_TOP"
    OUT="$REPORTS/lint/$CONFIG"
    mkdir -p "$OUT"
    run_logged "$OUT/verilator.log" \
        "$VERILATOR" \
        "${VERILATOR_FLAGS[@]}" \
        --top-module "$RTL_TOP" \
        "${PARAM_ARGS[@]}" \
        "${INCLUDE_ARGS[@]}" \
        "${DEFINE_ARGS[@]}" \
        "${RTL_FILES[@]}"
)


# ============================================================
# RUN_COMPILE
# ============================================================
run_compile() (
    load_config
    [[ -n "$TB_TOP" ]] || die "No testbench top configured"
    require_files \
        "${RTL_FILES[@]}" \
        "${TB_FILES[@]}" \
        "${TEST_FILES[@]}"
    parameter_args iverilog "$TB_TOP"
    OUT="$REPORTS/compile/$CONFIG"
    EXE="$BUILD_DIR/${TB_TOP}.vvp"
    mkdir -p "$OUT" "$BUILD_DIR"
    rm -f "$EXE"
    run_logged "$OUT/compile.log" \
        "$IVERILOG" \
        "${IVERILOG_FLAGS[@]}" \
        "${INCLUDE_ARGS[@]}" \
        "${DEFINE_ARGS[@]}" \
        -s "$TB_TOP" \
        "${PARAM_ARGS[@]}" \
        -o "$EXE" \
        "${RTL_FILES[@]}" \
        "${TB_FILES[@]}" \
        "${TEST_FILES[@]}"
)


# ============================================================
# RUN_SIM
# ============================================================
run_sim() (
    load_config
    EXE="$BUILD_DIR/${TB_TOP}.vvp"
    OUT="$REPORTS/simulation/$CONFIG"
    VCD="$WAVE_DIR/${DESIGN_NAME}.vcd"
    mkdir -p "$OUT" "$WAVE_DIR"
    require_files "$EXE"
    load_array SIM_ARGS simulation.runtime_args
    PASS_MARKER="$(cfg simulation.pass_marker --default '')"
    FAIL_MARKER="$(cfg simulation.fail_marker --default '')"
    WAVE_ARG="$(cfg simulation.wave_arg --default '')"
    WAVE_POLICY="$(cfg artifacts.waveform_policy --default always)"
    LIMIT="${TIMEOUT:-$(cfg simulation.timeout --default 120)}"
    rm -f "$VCD"
    case "$WAVE_POLICY" in
        always|on_failure)
            if [[ -n "$WAVE_ARG" ]]; then
                SIM_ARGS+=("$WAVE_ARG$VCD")
            fi
            ;;
        never)
            ;;
        *)
            die "Unknown waveform policy: $WAVE_POLICY"
            ;;
    esac
    run_logged "$OUT/simulation.log" \
        timeout "$LIMIT" \
        "$VVP" \
        "${VVP_FLAGS[@]}" \
        "$EXE" \
        "${SIM_ARGS[@]}"
    check_result \
        "$OUT/simulation.log" \
        "$PASS_MARKER" \
        "$FAIL_MARKER"
    if [[ "$WAVE_POLICY" == "on_failure" ]]; then
        rm -f "$VCD"
    fi
    echo "Simulation completed successfully"
)


# ============================================================
# RUN_SYNTH
# ============================================================
run_synth() (
    load_config
    require_files "${RTL_FILES[@]}"
    parameter_args yosys "$RTL_TOP"
    OUT="$REPORTS/synthesis/$CONFIG"
    SCRIPT="$OUT/generic.ys"
    mkdir -p "$OUT/netlists"
    {
        printf 'read_verilog -sv'
        for arg in "${INCLUDE_ARGS[@]}" "${DEFINE_ARGS[@]}"; do
            printf ' %s' "$arg"
        done
        for file in "${RTL_FILES[@]}"; do
            printf ' "%s"' "$file"
        done
        printf '\n'
        printf 'hierarchy -check -top %s' "$RTL_TOP"
        for arg in "${PARAM_ARGS[@]}"; do
            printf ' %s' "$arg"
        done
        printf '\n'
        printf 'synth -top %s\n' "$RTL_TOP"
        echo "check -assert"
        echo "stat"
        printf 'write_verilog -noattr "%s"\n' \
            "$OUT/netlists/${RTL_TOP}_generic.v"
        printf 'write_json "%s"\n' \
            "$OUT/netlists/${RTL_TOP}_generic.json"
    } > "$SCRIPT"
    run_logged "$OUT/generic.log" \
        "$YOSYS" \
        "${YOSYS_FLAGS[@]}" \
        -s "$SCRIPT"
)


# ============================================================
# RUN_SYNTH_TECH
# ============================================================
run_synth_tech() (
    load_config
    require_files "${RTL_FILES[@]}"
    parameter_args yosys "$RTL_TOP"
    LIBERTY="$(cfg technology.liberty --default '')"
    LIBERTY_ENV="$(cfg technology.liberty_env --default SKY130_LIBERTY)"
    if [[ -z "$LIBERTY" ]]; then
        LIBERTY="${!LIBERTY_ENV:-}"
    fi
    [[ -n "$LIBERTY" ]] || die "Liberty file not configured"
    require_files "$LIBERTY"
    OUT="$REPORTS/synthesis/$CONFIG"
    SCRIPT="$OUT/technology_mapping.ys"
    mkdir -p "$OUT/netlists"
    {
        printf 'read_verilog -sv'
        for arg in "${INCLUDE_ARGS[@]}" "${DEFINE_ARGS[@]}"; do
            printf ' %s' "$arg"
        done
        for file in "${RTL_FILES[@]}"; do
            printf ' "%s"' "$file"
        done
        printf '\n'
        printf 'hierarchy -check -top %s' "$RTL_TOP"
        for arg in "${PARAM_ARGS[@]}"; do
            printf ' %s' "$arg"
        done
        printf '\n'
        printf 'read_liberty -lib "%s"\n' "$LIBERTY"
        printf 'synth -top %s -noabc\n' "$RTL_TOP"
        printf 'dfflibmap -liberty "%s"\n' "$LIBERTY"
        printf 'abc -liberty "%s"\n' "$LIBERTY"
        echo "clean"
        echo "check -assert"
        printf 'stat -liberty "%s"\n' "$LIBERTY"
        printf 'write_verilog -noattr -noexpr "%s"\n' \
            "$OUT/netlists/${RTL_TOP}_mapped.v"
        printf 'write_json "%s"\n' \
            "$OUT/netlists/${RTL_TOP}_mapped.json"
    } > "$SCRIPT"
    run_logged "$OUT/technology_mapping.log" \
        "$YOSYS" \
        "${YOSYS_FLAGS[@]}" \
        -s "$SCRIPT"
)


# ============================================================
# RUN_SCHEMATIC
# ============================================================
run_schematic() (
    load_config
    LIBERTY="$(cfg technology.liberty --default '')"
    LIBERTY_ENV="$(cfg technology.liberty_env --default SKY130_LIBERTY)"
    if [[ -z "$LIBERTY" ]]; then
        LIBERTY="${!LIBERTY_ENV:-}"
    fi
    OUT="$REPORTS/synthesis/$CONFIG"
    NETLIST="$OUT/netlists/${RTL_TOP}_mapped.v"
    PREFIX="$OUT/schematics/$RTL_TOP"
    require_files "$LIBERTY" "$NETLIST"
    mkdir -p "$OUT/schematics"
    SCRIPT="$OUT/schematic.ys"
    {
        printf 'read_liberty -lib "%s"\n' "$LIBERTY"
        printf 'read_verilog -sv "%s"\n' "$NETLIST"
        printf 'hierarchy -check -top %s\n' "$RTL_TOP"
        printf 'show -format dot -prefix %s\n' "$PREFIX"
    } > "$SCRIPT"
    run_logged "$OUT/schematic.log" \
        "$YOSYS" -s "$SCRIPT"
    run_logged "$OUT/graphviz.log" \
        "$DOT" -Tsvg "$PREFIX.dot" -o "$PREFIX.svg"
    "$DOT" -Tpng "$PREFIX.dot" -o "$PREFIX.png"
    echo "Schematic generated: $PREFIX.png"
)


# ============================================================
# RUN_WAVE
# ============================================================
run_wave() (
    load_config
    VCD="${WAVE:-$WAVE_DIR/${DESIGN_NAME}.vcd}"
    require_tool "$GTKWAVE"
    require_files "$VCD"
    "$GTKWAVE" "${GTKWAVE_FLAGS[@]}" "$VCD"
)


# ============================================================
# RUN_LAYOUT
# ============================================================
run_layout() (
    load_config
    DESIGN_DIR="$(cfg openlane.design_dir)"
    RUN_DIR="${RUN:-$DESIGN_DIR/runs/RUN_$CONFIG}"
    "$OPENLANE" \
        --dockerized \
        --design-dir "$DESIGN_DIR" \
        --run-tag LAYOUT \
        --overwrite \
        --flow OpenInOpenROAD \
        --with-initial-state \
        "$RUN_DIR"/*-openroad-"$STAGE"/state_out.json \
        "$RUN_DIR/resolved.json"
)


# ============================================================
# RUN_REPORT
# ============================================================
run_report() (
    "$PYTHON" "$CONFIG_READER" report \
        --config "${CONFIG:-}" \
        --run "${RUN:-}"
)


# ============================================================
# RUN_DASHBOARD
# ============================================================
run_dashboard() (
    "$PYTHON" "$CONFIG_READER" dashboard \
        "${RUN:-}" \
        --config "${CONFIG:-}"
)


# ============================================================
# RUN_CLEAN
# ============================================================
run_clean() (
    load_config
    # Prevent accidental removal of arbitrary directories.
    [[ "$BUILDS" == "builds" ]] || \
        die "Automatic cleanup only permits builds/"
    [[ ! -L "$BUILDS" ]] || \
        die "Refusing to clean a symbolic link"
    rm -rf -- "$BUILDS"
    echo "Compiled builds removed"
    echo "Reports and waveforms preserved"
)


# ============================================================
# PHYSICAL
# ============================================================
physical() (
    load_config
    OPENLANE_CONFIG="$(cfg openlane.config)"
    DESIGN_DIR="$(cfg openlane.design_dir --default reports/rtl-to-gds)"
    require_tool "$OPENLANE"
    require_files "$OPENLANE_CONFIG"
    mkdir -p "$DESIGN_DIR"
    load_array PARAM_KEYS "configurations.$CONFIG"
    SYNTH_PARAMS=()
    for key in "${PARAM_KEYS[@]}"; do
        value="$(cfg "configurations.$CONFIG.$key")"
        SYNTH_PARAMS+=("$key=$value")
    done
    OVERRIDE_ARGS=()
    if (( ${#SYNTH_PARAMS[@]} > 0 )); then
        PARAM_STRING="$(IFS=,; echo "${SYNTH_PARAMS[*]}")"
        OVERRIDE_ARGS=(--override-config "SYNTH_PARAMETERS=$PARAM_STRING")
    fi
    print_config
    "$OPENLANE" \
        --dockerized \
        --design-dir "$DESIGN_DIR" \
        --run-tag "RUN_${CONFIG}" \
        --overwrite \
        "${OVERRIDE_ARGS[@]}" \
        "$(realpath "$OPENLANE_CONFIG")"
)


# ============================================================
# NEGATIVE
# ============================================================
negative() (
    load_config

    load_array NEGATIVE_TESTS negative_tests
    NEG_TIMEOUT="${TIMEOUT:-$(cfg negative_timeout --default 120)}"
    require_tool "$IVERILOG"
    require_tool "$VVP"
    require_tool timeout
    require_files "${RTL_FILES[@]}"
    [[ "$NEG_TIMEOUT" =~ ^[1-9][0-9]*$ ]] || die "TIMEOUT must be a positive integer"
    if (( ${#NEGATIVE_TESTS[@]} == 0 )); then
        echo "SKIPPED: No negative parameter tests configured"
        exit 0
    fi
    RUN_ID="invalid_params"
    RUN_REPORT_DIR="$REPORTS/invalid_params"
    RUN_BUILD_DIR="$BUILDS/invalid_params"
    reset_output_dir "$RUN_REPORT_DIR"
    reset_output_dir "$RUN_BUILD_DIR"
    SUMMARY_LOG="$RUN_REPORT_DIR/summary.log"
    SUMMARY_CSV="$RUN_REPORT_DIR/summary.csv"
    echo "test,status,compile_exit_code,simulation_exit_code" > "$SUMMARY_CSV"
    cp config.yaml "$RUN_REPORT_DIR/config.yaml"
    passed=0
    failed=0
    inconclusive=0
    timed_out=0
    {
        echo "========================================"
        echo "NEGATIVE PARAMETER TESTING"
        echo "========================================"
        echo "Design       : $DESIGN_NAME"
        echo "RTL top      : $RTL_TOP"
        echo "Run ID       : $RUN_ID"
        echo "Total tests  : ${#NEGATIVE_TESTS[@]}"
        echo "Timeout      : $NEG_TIMEOUT seconds"
        echo "========================================"
    } | tee "$SUMMARY_LOG"
    for test_name in "${NEGATIVE_TESTS[@]}"; do
        echo
        echo "========================================"
        echo "Testing: $test_name"
        echo "========================================"
        [[ "$test_name" =~ ^[a-zA-Z0-9_-]+$ ]] || die "Invalid negative test name: $test_name"
        TEST_REPORT_DIR="$RUN_REPORT_DIR/$test_name"
        TEST_BUILD_DIR="$RUN_BUILD_DIR/$test_name"
        mkdir -p "$TEST_REPORT_DIR" "$TEST_BUILD_DIR"
        EXE="$TEST_BUILD_DIR/${RTL_TOP}.vvp"
        COMPILE_LOG="$TEST_REPORT_DIR/compile.log"
        SIM_LOG="$TEST_REPORT_DIR/simulation.log"
        EXPECTED_ERROR="$(cfg "negative_tests.$test_name.expected_error")"
        FAILURE_STAGE="$(cfg "negative_tests.$test_name.failure_stage" --default simulation)"
        [[ -n "$EXPECTED_ERROR" ]] || die "Expected error is empty for $test_name"
        case "$FAILURE_STAGE" in
            compile|simulation|either) ;;
            *) die "Invalid failure stage: $FAILURE_STAGE" ;;
        esac
        PARAM_ARGS=()
        load_array PARAM_KEYS "negative_tests.$test_name.parameters"
        (( ${#PARAM_KEYS[@]} > 0 )) || die "No parameters configured for $test_name"
        for key in "${PARAM_KEYS[@]}"; do
            [[ "$key" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || die "Invalid parameter name: $key"
            value="$(cfg "negative_tests.$test_name.parameters.$key")"
            PARAM_ARGS+=("-P${RTL_TOP}.${key}=${value}")
        done
        cfg "negative_tests.$test_name.parameters" --format json > "$TEST_REPORT_DIR/parameters.json"
        echo "Parameters:"
        cat "$TEST_REPORT_DIR/parameters.json"
        echo "Expected error : $EXPECTED_ERROR"
        echo "Failure stage  : $FAILURE_STAGE"
        STATUS="FAIL"
        COMPILE_RC=0
        SIM_RC="NA"
        if run_logged "$COMPILE_LOG" \
            timeout "$NEG_TIMEOUT" \
            "$IVERILOG" \
            "${IVERILOG_FLAGS[@]}" \
            "${INCLUDE_ARGS[@]}" \
            "${DEFINE_ARGS[@]}" \
            -s "$RTL_TOP" \
            "${PARAM_ARGS[@]}" \
            -o "$EXE" \
            "${RTL_FILES[@]}"
        then
            echo "Compilation completed"
            if [[ "$FAILURE_STAGE" == "compile" ]]; then
                STATUS="FAIL"
                echo "FAIL: Expected compilation failure did not occur"
            else
                if run_logged "$SIM_LOG" \
                    timeout "$NEG_TIMEOUT" \
                    "$VVP" \
                    "${VVP_FLAGS[@]}" \
                    "$EXE"
                then
                    SIM_RC=0
                    STATUS="FAIL"
                    echo "FAIL: Invalid parameters were not rejected"
                else
                    SIM_RC=$?
                    if (( SIM_RC == 124 )); then
                        STATUS="TIMEOUT"
                        echo "TIMEOUT: Simulation exceeded time limit"
                    elif tail -n +3 "$SIM_LOG" | grep -F -- "$EXPECTED_ERROR" >/dev/null
                    then
                        STATUS="PASS"
                        echo "PASS: Expected simulation error detected"
                    else
                        STATUS="FAIL"
                        echo "FAIL: Unexpected simulation error"
                    fi
                fi
            fi
        else
            COMPILE_RC=$?
            if (( COMPILE_RC == 124 )); then
                STATUS="TIMEOUT"
                echo "TIMEOUT: Compilation exceeded time limit"
            elif [[ "$FAILURE_STAGE" == "compile" || "$FAILURE_STAGE" == "either" ]]
            then
                if tail -n +3 "$COMPILE_LOG" | grep -F -- "$EXPECTED_ERROR" >/dev/null
                then
                    STATUS="PASS"
                    echo "PASS: Expected compilation error detected"
                else
                    STATUS="FAIL"
                    echo "FAIL: Unexpected compilation error"
                fi
            else
                STATUS="INCONCLUSIVE"
                echo "INCONCLUSIVE: Compilation failed before simulation"
            fi
        fi
        case "$STATUS" in
            PASS) passed=$((passed + 1)) ;;
            FAIL) failed=$((failed + 1)) ;;
            INCONCLUSIVE) inconclusive=$((inconclusive + 1)) ;;
            TIMEOUT) timed_out=$((timed_out + 1)) ;;
        esac
        printf '%s,%s,%s,%s\n' "$test_name" "$STATUS" "$COMPILE_RC" "$SIM_RC" >> "$SUMMARY_CSV"
        echo "RESULT: $STATUS"
    done
    {
        echo
        echo "========================================"
        echo "NEGATIVE PARAMETER TEST SUMMARY"
        echo "========================================"
        echo "Total tests  : ${#NEGATIVE_TESTS[@]}"
        echo "Passed       : $passed"
        echo "Failed       : $failed"
        echo "Inconclusive : $inconclusive"
        echo "Timed out    : $timed_out"
        echo
        echo "Reports : $RUN_REPORT_DIR"
        echo "Builds  : $RUN_BUILD_DIR"
        echo "CSV     : $SUMMARY_CSV"
        echo "========================================"
    } | tee -a "$SUMMARY_LOG"
    if (( failed > 0 || inconclusive > 0 || timed_out > 0 )); then
        echo "NEGATIVE PARAMETER TESTING FAILED" | tee -a "$SUMMARY_LOG"
        exit 1
    fi
    echo "ALL NEGATIVE PARAMETER TESTS PASSED" | tee -a "$SUMMARY_LOG"
    exit 0
)

# ============================================================
# KLAYOUT GDS VIEWER
# ============================================================

klayout_view() (

    load_config

    require_tool klayout

    DESIGN_DIR="$(cfg openlane.design_dir)"

    RUN_DIR="${RUN:-$DESIGN_DIR/runs/RUN_$CONFIG}"

    GDS_DIR="$RUN_DIR/final/gds"

    [[ -d "$GDS_DIR" ]] ||
        die "GDS directory not found: $GDS_DIR"

    GDS_FILES=("$GDS_DIR"/*.gds)

    GDS_FILE="${GDS_FILES[0]}"

    require_files "$GDS_FILE"

    echo "========================================"
    echo "KLAYOUT GDS VIEWER"
    echo "========================================"

    echo "Design        : $DESIGN_NAME"
    echo "Configuration : $CONFIG"
    echo "Run directory : $RUN_DIR"
    echo "GDS file      : $GDS_FILE"

    echo "========================================"

    klayout "$GDS_FILE"

)


# Keep Make dependency semantics; direct calls also support composite commands.
main() {
    case "${1:-help}" in
        help) run_help ;;
        doctor) run_doctor ;;
        versions) run_versions ;;
        validate) run_validate ;;
        elaborate) run_elaborate ;;
        lint-verible) run_lint_verible ;;
        lint-verilator) run_lint_verilator ;;
        lint) run_lint_verible; run_lint_verilator ;;
        compile) run_compile ;;
        sim-only) run_sim ;;
        sim|directed) run_compile; run_sim ;;
        regression|regression-seeded) regression ;;
        coverage|code-coverage) coverage ;;
        negative|invalid-params) negative ;;
        fault-injection) fault_injection ;;
        synth) run_synth ;;
        synth-tech) run_synth_tech ;;
        schematic) run_schematic ;;
        wave) run_wave ;;
        physical|openlane) physical ;;
        layout) STAGE="${STAGE:-detailedplacement}" run_layout ;;
        report) run_report ;;
        dashboard) run_dashboard ;;
        klayout) klayout_view ;;
        all) run_elaborate; run_lint_verible; run_lint_verilator; run_compile; run_sim; run_synth ;;
        full) main all; regression; negative; coverage; run_synth_tech; physical; run_report ;;
        clean) run_clean ;;
        *) die "Unknown command: $1" ;;
    esac
}
main "$@"
