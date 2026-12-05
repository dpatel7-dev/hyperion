#!/bin/bash
# ═════════════════════════════════════════════════════
# HYPERION TEST SUITE — v1.9
#
# Usage:
#   ./run_tests.sh          menu
#   ./run_tests.sh all      every simulation + synthesis test
#   ./run_tests.sh sim      simulation tests only
#   ./run_tests.sh synth    synthesis tests only
#   ./run_tests.sh list     the test list, for tools/lab.py
#
# HOW TO ADD A TEST
#   Add ONE line to the TESTS list below. The counts, the menu
#   and the single-module picker all update themselves.
#
#   "Name | files | text printed when it passes | synthesis top module"
#
#   files  every .v file the test needs, testbench last.
#          Synthesis uses the same list minus the simulation/ files,
#          so a missing dependency fails in both places, not just one.
#   text   use - for a synthesis-only entry (no testbench)
#   top    use - to skip synthesis for that entry
#
#   Lines that start with # are group headings.
# ═════════════════════════════════════════════════════

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
DIM='\033[2m'
BOLD='\033[1m'
PURPLE='\033[0;35m'
NC='\033[0m'

PASS=0; FAIL=0; SIM_PASS=0; SIM_FAIL=0; SYN_PASS=0; SYN_FAIL=0
START_TIME=$(date +%s)

# ── shared file groups ──
BASE="verilog/mac_unit.v verilog/relu_unit.v verilog/bias_unit.v verilog/reduction_unit.v verilog/systolic_array_16x16.v"
BASE32="verilog/mac_unit.v verilog/systolic_array_32x32.v verilog/reduction_unit_32x32.v"
ATTN="verilog/softmax_unit.v verilog/attention_unit.v"
TRANSFORMER="verilog/layernorm_unit.v $ATTN verilog/ffn_unit.v verilog/transformer_block.v"
GPT2="$TRANSFORMER verilog/transformer_deep.v verilog/transformer_gpt2_mini.v verilog/transformer_gpt2.v"

# ═════════════════════════════════════════════════════
# THE TEST LIST — the only place tests are defined
# ═════════════════════════════════════════════════════
TESTS=(
"# Core compute"
"MAC unit                      | verilog/mac_unit.v simulation/mac_unit_test.v | MAC unit working correctly | mac_unit"
"SRAM                          | verilog/sram.v simulation/sram_test.v | Hyperion SRAM working | -"
"Controller                    | verilog/controller.v simulation/controller_test.v | Hyperion controller test complete | -"
"Systolic array 8x8            | verilog/mac_unit.v verilog/systolic_array_8x8.v simulation/systolic_8x8_test.v | 64 MAC units running in parallel | systolic_array_8x8"
"Systolic array 16x16          | verilog/mac_unit.v verilog/systolic_array_16x16.v simulation/systolic_16x16_test.v | 256 MAC units running in parallel | systolic_array_16x16"
"ReLU unit                     | verilog/relu_unit.v simulation/relu_test.v | Hyperion ReLU unit working | relu_unit"
"Bias unit                     | verilog/bias_unit.v simulation/bias_test.v | Hyperion bias unit working | bias_unit"
"Reduction unit 16x16          | verilog/reduction_unit.v simulation/reduction_test.v | Hyperion reduction unit working | reduction_unit"
"Reduction unit 32x32          | verilog/reduction_unit_32x32.v | - | reduction_unit_32x32"
"Full chip 8x8 pipeline        | verilog/mac_unit.v verilog/sram.v verilog/systolic_array_8x8.v verilog/controller.v verilog/hyperion_top_8x8.v simulation/hyperion_8x8_test.v | This is Hyperion v0.6 | hyperion_top_8x8"

"# Neural network layers"
"Complete neural net layer     | $BASE verilog/hyperion_layer.v simulation/hyperion_layer_test.v | mathematically complete | hyperion_layer"
"Hyperion Deep — 2 layers      | $BASE verilog/hyperion_layer.v verilog/hyperion_deep.v simulation/hyperion_deep_test.v | Hyperion DEEP — 2 stacked layers complete | hyperion_deep"
"Hyperion Deeper — 3 layers    | $BASE verilog/hyperion_layer.v verilog/hyperion_deeper.v simulation/hyperion_deeper_test.v | Hyperion DEEPER — 3 layers complete | hyperion_deeper"
"32x32 layer — 1024 MACs       | $BASE32 verilog/hyperion_layer_32x32.v simulation/layer32_test.v | Hyperion 32x32 layer — 1024 MACs verified | hyperion_layer_32x32"

"# Training"
"Gradient unit                 | verilog/gradient_unit.v simulation/gradient_test.v | Hyperion gradient unit working | gradient_unit"
"Weight update unit            | verilog/weight_update_unit.v simulation/weight_update_test.v | Hyperion weight update unit working | weight_update_unit"
"FFN trainer                   | verilog/ffn_unit.v verilog/ffn_trainer.v simulation/ffn_trainer_test.v | Hyperion FFN trainer working | -"

"# Transformer"
"Softmax unit                  | verilog/softmax_unit.v simulation/softmax_test.v | Hyperion softmax unit working | softmax_unit"
"Attention unit                | $ATTN simulation/attention_test.v | Hyperion attention unit working | attention_unit"
"Multi-head attention          | verilog/multi_head_attention.v simulation/mha_test.v | Hyperion multi-head attention working | multi_head_attention"
"LayerNorm unit                | verilog/layernorm_unit.v simulation/layernorm_test.v | Hyperion LayerNorm unit working | layernorm_unit"
"FFN unit                      | verilog/ffn_unit.v simulation/ffn_test.v | Hyperion FFN unit working | ffn_unit"
"Transformer block             | $TRANSFORMER simulation/transformer_test.v | Hyperion transformer block complete | transformer_block"
"Transformer deep — 2 blocks   | $TRANSFORMER verilog/transformer_deep.v simulation/transformer_deep_test.v | Hyperion transformer deep complete | transformer_deep"
"GPT-2 mini — 4 blocks         | $TRANSFORMER verilog/transformer_deep.v verilog/transformer_gpt2_mini.v simulation/gpt2_mini_test.v | Hyperion GPT-2 mini complete | -"
"GPT-2 — 12 blocks             | $GPT2 simulation/gpt2_test.v | Hyperion GPT-2 complete | -"

"# Language model"
"Positional encoding           | verilog/positional_encoding.v simulation/pe_test.v | Hyperion positional encoding working | positional_encoding"
"Embedding table               | verilog/embedding_table.v simulation/embedding_test.v | Hyperion embedding table working | embedding_table"
"GPT-2 full pipeline           | verilog/positional_encoding.v $GPT2 verilog/hyperion_gpt2_full.v simulation/gpt2_full_test.v | Hyperion GPT-2 full pipeline complete | -"

"# Hyperion's unique features"
"BF16 units                    | verilog/bf16_mul.v verilog/bf16_add.v verilog/bf16_mac.v simulation/bf16_test.v | Hyperion BF16 units working | bf16_mac"
"LoRA unit                     | verilog/lora_unit.v simulation/lora_test.v | Hyperion LoRA unit working | lora_unit"
"Adaptive precision controller | verilog/adaptive_precision_ctrl.v simulation/adaptive_ctrl_test.v | Hyperion adaptive precision controller working | adaptive_precision_ctrl"

"# FPGA boards (Arty A7-35T, Tang Nano 20K)"
"UART                          | verilog/uart.v simulation/uart_test.v | UART loopback works | uart"
"FPGA top-level wrapper        | verilog/uart.v verilog/hyperion_fpga_top.v simulation/fpga_top_test.v | Hyperion FPGA core working | hyperion_fpga_top"
"Tang Nano 20K board          | verilog/uart.v verilog/hyperion_fpga_top.v fpga/tangnano20k/hyperion_tangnano20k.v simulation/tangnano20k_test.v | Hyperion on a Tang Nano 20K: working | hyperion_tangnano20k"
)

# ═════════════════════════════════════════════════════
# HELPERS
# ═════════════════════════════════════════════════════

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

is_heading() { [[ "$1" == \#* ]]; }

# split one TESTS line into T_NAME, T_FILES, T_EXPECT, T_TOP
parse_test() {
    local name files expect top
    IFS='|' read -r name files expect top <<< "$1"
    T_NAME=$(trim "$name")
    T_FILES=$(trim "$files")
    T_EXPECT=$(trim "$expect")
    T_TOP=$(trim "$top")
}

# synthesis files = test files without the testbench
synth_files() {
    local f out=""
    for f in $1; do
        [[ "$f" == simulation/* ]] || out="$out $f"
    done
    printf '%s' "${out# }"
}

# ── count everything once, from the list ──
SIM_TOTAL=0; SYN_TOTAL=0; MOD_TOTAL=0
for entry in "${TESTS[@]}"; do
    is_heading "$entry" && continue
    parse_test "$entry"
    MOD_TOTAL=$((MOD_TOTAL + 1))
    [ "$T_EXPECT" != "-" ] && SIM_TOTAL=$((SIM_TOTAL + 1))
    [ "$T_TOP"    != "-" ] && SYN_TOTAL=$((SYN_TOTAL + 1))
done
ALL_TOTAL=$((SIM_TOTAL + SYN_TOTAL))

# ./run_tests.sh list → every test, one per line: name|files|pass text|top
# (no header, no tools needed; tools/lab.py reads this so the test list lives in one place)
if [ "$1" == "list" ]; then
    for entry in "${TESTS[@]}"; do
        is_heading "$entry" && continue
        parse_test "$entry"
        printf '%s|%s|%s|%s\n' "$T_NAME" "$T_FILES" "$T_EXPECT" "$T_TOP"
    done
    exit 0
fi

section() {
    echo ""
    echo -e "  ${CYAN}${BOLD}$1${NC}"
    echo -e "  ${DIM}$(printf '─%.0s' {1..50})${NC}"
}

# group headings are printed only when a test in that group runs
PENDING_HEADING=""
flush_heading() {
    if [ -n "$PENDING_HEADING" ]; then
        echo ""
        echo -e "  ${DIM}${PENDING_HEADING#\# }${NC}"
        PENDING_HEADING=""
    fi
}

# print a test name padded to a fixed width
# (counts characters, not bytes, so names with "—" still line up)
print_name() {
    local name="$1" width=44
    local pad=$((width - ${#name}))
    [ $pad -lt 1 ] && pad=1
    printf "  %s%*s" "$name" "$pad" ""
}

show_lines() {   # print a few lines of output, dimmed, to help debugging
    local line
    while IFS= read -r line; do
        printf "  ${DIM}      %s${NC}\n" "$line"
    done
}

# ═════════════════════════════════════════════════════
# RUNNERS
# ═════════════════════════════════════════════════════

# simulation: compile, run, look for the pass text.
# Also fails if the testbench printed ✗ or Timeout, because some
# testbenches print their final "working!" line even after a check failed.
run_test() {
    local NAME=$1 FILES=$2 EXPECT=$3 ID=$4
    local BIN="/tmp/hyperion_sim_$ID"
    local OUTPUT
    print_name "$NAME"
    OUTPUT=$(iverilog -o "$BIN" $FILES 2>&1 && vvp "$BIN" 2>&1)
    if echo "$OUTPUT" | grep -qF -- "$EXPECT" && ! echo "$OUTPUT" | grep -qE "✗|^Timeout"; then
        echo -e "${GREEN}✓ pass${NC}"
        PASS=$((PASS + 1)); SIM_PASS=$((SIM_PASS + 1))
    else
        echo -e "${RED}✗ fail${NC}"
        if ! echo "$OUTPUT" | grep -qF -- "$EXPECT"; then
            echo -e "  ${DIM}      expected: $EXPECT${NC}"
        fi
        echo "$OUTPUT" | grep -E "error|Error|ERROR|✗|^Timeout" | head -3 | show_lines
        FAIL=$((FAIL + 1)); SIM_FAIL=$((SIM_FAIL + 1))
    fi
}

# synthesis: yosys must finish and report a cell count
run_synth() {
    local NAME=$1 TOP=$2 FILES=$3
    local OUTPUT CELLS
    print_name "$NAME"
    OUTPUT=$(yosys -p "read_verilog $FILES
synth -top $TOP
stat" 2>&1)
    # old yosys prints "Number of cells: N", newer prints "N cells"
    CELLS=$(echo "$OUTPUT" | awk '/Number of cells:/ {n=$NF} /^ *[0-9]+ +cells *$/ {n=$1} END {print n}')
    if [ -n "$CELLS" ]; then
        echo -e "${GREEN}✓ pass${NC}  ${DIM}${CELLS} gates${NC}"
        PASS=$((PASS + 1)); SYN_PASS=$((SYN_PASS + 1))
    else
        echo -e "${RED}✗ fail${NC}"
        echo "$OUTPUT" | grep -E "ERROR|error" | head -3 | show_lines
        FAIL=$((FAIL + 1)); SYN_FAIL=$((SYN_FAIL + 1))
    fi
}

run_sim_tests() {
    section "Simulation tests — $SIM_TOTAL total"
    local entry id=0
    PENDING_HEADING=""
    for entry in "${TESTS[@]}"; do
        if is_heading "$entry"; then PENDING_HEADING="$entry"; continue; fi
        id=$((id + 1))
        parse_test "$entry"
        [ "$T_EXPECT" == "-" ] && continue
        flush_heading
        run_test "$T_NAME" "$T_FILES" "$T_EXPECT" "$id"
    done
}

run_synth_tests() {
    section "Hardware synthesis tests — $SYN_TOTAL total"
    local entry
    PENDING_HEADING=""
    for entry in "${TESTS[@]}"; do
        if is_heading "$entry"; then PENDING_HEADING="$entry"; continue; fi
        parse_test "$entry"
        [ "$T_TOP" == "-" ] && continue
        flush_heading
        run_synth "$T_NAME" "$T_TOP" "$(synth_files "$T_FILES")"
    done
}

# run simulation and/or synthesis for module number $1
run_single() {
    local want=$1 entry id=0
    for entry in "${TESTS[@]}"; do
        is_heading "$entry" && continue
        id=$((id + 1))
        if [ "$id" -eq "$want" ]; then
            parse_test "$entry"
            section "Single module test — $T_NAME"
            [ "$T_EXPECT" != "-" ] && run_test  "Simulation" "$T_FILES" "$T_EXPECT" "$id"
            [ "$T_TOP"    != "-" ] && run_synth "Synthesis"  "$T_TOP" "$(synth_files "$T_FILES")"
            return 0
        fi
    done
    return 1
}

show_module_menu() {
    local entry id=0
    echo ""
    echo -e "  ${WHITE}${BOLD}Select module:${NC}"
    for entry in "${TESTS[@]}"; do
        if is_heading "$entry"; then
            echo ""
            echo -e "  ${DIM}${entry#\# }${NC}"
            continue
        fi
        id=$((id + 1))
        parse_test "$entry"
        printf "  ${CYAN}[%2d]${NC}  %s\n" "$id" "$T_NAME"
    done
    echo ""
}

print_results() {
    END_TIME=$(date +%s)
    ELAPSED=$((END_TIME - START_TIME))
    TOTAL=$((PASS + FAIL))
    echo ""
    echo -e "  ${DIM}$(printf '═%.0s' {1..60})${NC}"
    echo ""
    if [ $FAIL -eq 0 ]; then
        echo -e "  ${GREEN}${BOLD}  ✓  All $TOTAL tests passed${NC}"
    else
        echo -e "  ${RED}${BOLD}  ✗  $FAIL of $TOTAL tests failed${NC}"
    fi
    echo ""
    [ $((SIM_PASS + SIM_FAIL)) -gt 0 ] && echo -e "  ${DIM}  Simulation   ${NC}${GREEN}$SIM_PASS passed${NC}  ${DIM}/  ${NC}${RED}$SIM_FAIL failed${NC}"
    [ $((SYN_PASS + SYN_FAIL)) -gt 0 ] && echo -e "  ${DIM}  Synthesis    ${NC}${GREEN}$SYN_PASS passed${NC}  ${DIM}/  ${NC}${RED}$SYN_FAIL failed${NC}"
    echo -e "  ${DIM}  Time         ${NC}${WHITE}${ELAPSED}s${NC}"
    echo ""
    echo -e "  ${DIM}$(printf '─%.0s' {1..60})${NC}"
    echo -e "  ${DIM}  Hyperion v1.9  ·  $SIM_TOTAL sim / $SYN_TOTAL synth  ·  MHA · LoRA · BF16 · FPGA${NC}"
    echo -e "  ${DIM}$(printf '─%.0s' {1..60})${NC}"
    echo ""
    # exit code 1 when anything failed, so scripts and CI can tell
    [ $FAIL -eq 0 ]
}

# ═════════════════════════════════════════════════════
# HEADER
# ═════════════════════════════════════════════════════
[ -t 1 ] && clear
echo ""
echo -e "${PURPLE}${BOLD}"
echo "  ██╗  ██╗██╗   ██╗██████╗ ███████╗██████╗ ██╗ ██████╗ ███╗   ██╗"
echo "  ██║  ██║╚██╗ ██╔╝██╔══██╗██╔════╝██╔══██╗██║██╔═══██╗████╗  ██║"
echo "  ███████║ ╚████╔╝ ██████╔╝█████╗  ██████╔╝██║██║   ██║██╔██╗ ██║"
echo "  ██╔══██║  ╚██╔╝  ██╔═══╝ ██╔══╝  ██╔══██╗██║██║   ██║██║╚██╗██║"
echo "  ██║  ██║   ██║   ██║     ███████╗██║  ██║██║╚██████╔╝██║ ╚████║"
echo "  ╚═╝  ╚═╝   ╚═╝   ╚═╝     ╚══════╝╚═╝  ╚═╝╚═╝ ╚═════╝ ╚═╝  ╚═══╝"
echo -e "${NC}"
echo -e "  ${DIM}AI Accelerator Chip  ·  Test Suite v1.9  ·  $(date '+%Y-%m-%d %H:%M')${NC}"
echo ""
echo -e "  ${DIM}$(printf '═%.0s' {1..60})${NC}"
echo -e "  ${WHITE}${BOLD}  Modules: $MOD_TOTAL   ·   $SIM_TOTAL simulation   ·   $SYN_TOTAL synthesis${NC}"
echo -e "  ${DIM}$(printf '═%.0s' {1..60})${NC}"

# ═════════════════════════════════════════════════════
# AUTO-INSTALL REQUIRED TOOLS
# ═════════════════════════════════════════════════════
MISSING=""
command -v iverilog &> /dev/null || MISSING="$MISSING iverilog"
command -v yosys    &> /dev/null || MISSING="$MISSING yosys"

if [ -n "$MISSING" ]; then
    echo -e "\n  ${YELLOW}⚠  installing:${NC}${WHITE}${MISSING}${NC}"
    echo -e "  ${DIM}  refreshing package lists (first run only)...${NC}"
    # fresh Codespaces have stale package lists, so update first
    sudo apt-get update -qq
    sudo apt-get install -y -qq $MISSING
    STILL_MISSING=""
    command -v iverilog &> /dev/null || STILL_MISSING="$STILL_MISSING iverilog"
    command -v yosys    &> /dev/null || STILL_MISSING="$STILL_MISSING yosys"
    if [ -n "$STILL_MISSING" ]; then
        echo -e "\n  ${RED}✗  install failed for:${NC}${WHITE}${STILL_MISSING}${NC}"
        echo -e "  ${DIM}  try manually:${NC} ${WHITE}sudo apt-get update && sudo apt-get install -y$STILL_MISSING${NC}"
        exit 1
    fi
    echo -e "  ${GREEN}✓  tools installed${NC}"
fi

# ═════════════════════════════════════════════════════
# COMMAND-LINE MODES
# ═════════════════════════════════════════════════════
case "$1" in
    all)   run_sim_tests; run_synth_tests; print_results; exit $? ;;
    sim)   run_sim_tests;                  print_results; exit $? ;;
    synth) run_synth_tests;                print_results; exit $? ;;
    "")    ;;  # no argument → show the menu below
    *)     echo -e "\n  ${RED}Unknown option: $1${NC}"
           echo -e "  ${DIM}  use: ./run_tests.sh [all | sim | synth | list]${NC}\n"
           exit 1 ;;
esac

# ═════════════════════════════════════════════════════
# MENU
# ═════════════════════════════════════════════════════
echo ""
echo -e "  ${WHITE}${BOLD}Select tests to run:${NC}"
echo ""
echo -e "  ${CYAN}[1]${NC}  ${WHITE}All tests${NC}        ${DIM}$ALL_TOTAL tests — simulation + synthesis${NC}"
echo -e "  ${CYAN}[2]${NC}  ${WHITE}Simulation only${NC}  ${DIM}$SIM_TOTAL tests — verify correct output${NC}"
echo -e "  ${CYAN}[3]${NC}  ${WHITE}Synthesis only${NC}   ${DIM}$SYN_TOTAL tests — verify gate counts${NC}"
echo -e "  ${CYAN}[4]${NC}  ${WHITE}Single module${NC}    ${DIM}pick one of $MOD_TOTAL modules${NC}"
echo ""
echo -e "  ${DIM}$(printf '─%.0s' {1..60})${NC}"
echo ""
printf "  ${CYAN}›${NC} "
read -r CHOICE

case $CHOICE in
    1) run_sim_tests; run_synth_tests ;;
    2) run_sim_tests ;;
    3) run_synth_tests ;;
    4)
        show_module_menu
        printf "  ${CYAN}›${NC} "
        read -r MOD
        if ! [[ "$MOD" =~ ^[0-9]+$ ]] || ! run_single "$MOD"; then
            echo -e "\n  ${RED}Invalid selection${NC}"
            exit 1
        fi ;;
    *) echo -e "\n  ${RED}Invalid selection${NC}"; exit 1 ;;
esac

print_results
