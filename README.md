# Hyperion — AI Accelerator Chip

![Language](https://img.shields.io/badge/language-Verilog-blue)
![Status](https://img.shields.io/badge/status-active-brightgreen)
![Age](https://img.shields.io/badge/built%20at%20age-12-purple)
![Gates](https://img.shields.io/badge/logic%20gates-664%2C775-orange)
![Tests](https://github.com/dpatel7-dev/hyperion/actions/workflows/tests.yml/badge.svg)

> A fully functional 2-layer deep AI accelerator chip designed
> from scratch in Verilog, Built at age 12 with way to much free time :)

## What is Hyperion?

Hyperion is a custom AI chip architecture designed to accelerate
neural network inference. It was built from scratch without any
chip design templates or tutorials — starting from a single
multiply-accumulate unit and growing into a complete 2-layer deep
neural network pipeline with 512 MAC operations per inference pass,
verified by real hardware synthesis tools.

The architecture matches the fundamental design pattern of Google's
TPU and every modern AI accelerator: systolic array compute,
on-chip memory, autonomous control, and a complete layer pipeline
of matrix multiply → bias → activation.

## Hardware spec

| Metric | Value |
|--------|-------|
| Logic gates (total) | **296,650** |
| Flip flops | 8,196 |
| MAC units per layer | 256 (16×16 array) |
| Total MAC operations | 512 (2 layers) |
| Neural net layers | 2 stacked |
| FPGA usage | ~56% of Arty A7 |
| Simulation tests | 33 |
| Synthesis tests | 28 |
| Total tests | **61** (GitHub runs them all on every change) |
| Hyperion TPU | 8×8 int8 systolic tile, 64 multiply-adds per clock, its own command set |
| Real board | Arty A7-100T, with a Jetson Orin Nano as its helper, in [hyperion-hardware](https://github.com/dpatel7-dev/hyperion-hardware) |

## Benchmark results

| Matrix size | CPU time | Hyperion time | Speedup |
|-------------|----------|---------------|---------|
| 4×4 | 0.40ms | 0.0069ms | 58× |
| 8×8 | 1.98ms | 0.0051ms | 389× |
| 16×16 | 25.61ms | 0.1287ms | 199× |
| 32×32 | 93.94ms | 0.0083ms | 11,289× |
| 64×64 | 289.30ms | 0.0227ms | **12,746×** |

## Architecture
```
┌──────────────────────────────────────────────────┐
│                 HYPERION DEEP                    │
│                                                  │
│  ┌─────────────────────────────────────────────┐ │
│  │              LAYER 1                        │ │
│  │  inputs → [16×16 systolic] → bias → ReLU   │ │
│  │              256 MACs                       │ │
│  └───────────────────┬─────────────────────────┘ │
│                      │ layer 1 output             │
│                      ▼                            │
│  ┌─────────────────────────────────────────────┐ │
│  │              LAYER 2                        │ │
│  │  layer1 → [16×16 systolic] → bias → ReLU   │ │
│  │              256 MACs                       │ │
│  └───────────────────┬─────────────────────────┘ │
│                      │                            │
│                   output                          │
└──────────────────────────────────────────────────┘
```

**Layer formula:** `output = ReLU(input × weight + bias)`

**Full chip pipeline:** IDLE → LOAD → COMPUTE → OUTPUT → DONE

One start signal triggers the entire 2-layer pipeline automatically.

## Synthesis results — verified by Yosys
```
MAC unit:            571 gates
ReLU unit:           272 gates
Bias unit:         1,824 gates
16×16 array:     146,176 gates  (256 MACs)
Complete layer:  148,320 gates  (array + bias + ReLU)
Hyperion Deep:   296,650 gates  (2 full layers)
```

## Key results

- **296,650 logic gates** — verified by Yosys synthesis
- **61 tests** — simulation and synthesis, run by GitHub on every change
- **Hyperion TPU** — an 8×8 systolic tile with a command processor: a computer sends matrices over a
  serial cable, Hyperion multiplies them (64 multiply-adds every clock) and sends the answer back
- **Builds for a real board** — an Arty A7-100T (16×16 tile, 100 MHz): everything about boards lives in
  [hyperion-hardware](https://github.com/dpatel7-dev/hyperion-hardware) (the board build, the bitstream,
  a virtual board test, and the Python program that talks to the real board)
- **12,746×** faster than CPU at 64×64 matrix multiply
- **512 MAC operations** per inference pass
- **2 stacked layers** — same architecture as GPT, different scale
- **100% improvement** solving XOR in Python simulation
- **0.0001 final loss** — four perfect predictions
- **Complete layer formula** — `input × weight + bias → ReLU`

## What I learned building this

Five real hardware and AI problems hit and solved personally:

1. **Dying ReLU** — gradients zeroed out, chip stopped learning.
   Fixed by switching to tanh activation.
2. **Learning rate sensitivity** — too high caused overshoot.
   Tuned manually through experimentation.
3. **Weight initialization** — bad random seed caused network
   to get stuck. Fixed by testing different initializations.
4. **Hardware timing** — race conditions between SRAM and
   systolic array. Fixed with output latches and state tracking.
5. **Output naming conflicts** — duplicate port names in 16×16
   array. Fixed by switching to row-column naming convention
   and using Python to generate the Verilog automatically.

## Repository structure
```
hyperion/
├── verilog/                      # chip design files
│   ├── mac_unit.v                # multiply-accumulate unit
│   ├── systolic_array.v          # 4×4  — 16 MAC units
│   ├── systolic_array_8x8.v      # 8×8  — 64 MAC units
│   ├── systolic_array_16x16.v    # 16×16 — 256 MAC units
│   ├── sram.v                    # on-chip weight storage
│   ├── controller.v              # autonomous FSM sequencer
│   ├── relu_unit.v               # ReLU activation
│   ├── bias_unit.v               # bias addition
│   ├── hyperion_top.v            # 4×4 full chip
│   ├── hyperion_top_8x8.v        # 8×8 full chip
│   ├── hyperion_layer.v          # complete layer (×W+b→ReLU)
│   ├── hyperion_deep.v           # 2 stacked layers
│   ├── hyperion_tile.v           # 8×8 systolic tile (int8 × int8 → int32), wave-fed like a TPU
│   └── hyperion_tpu.v            # the tile + memory + a command processor ← what goes on the board
├── simulation/                   # testbenches
│   ├── mac_unit_test.v
│   ├── systolic_test.v
│   ├── systolic_8x8_test.v
│   ├── systolic_16x16_test.v
│   ├── sram_test.v
│   ├── controller_test.v
│   ├── relu_test.v
│   ├── bias_test.v
│   ├── hyperion_top_test.v
│   ├── hyperion_8x8_test.v
│   ├── hyperion_layer_test.v
│   ├── hyperion_deep_test.v
│   ├── hyperion_tile_test.v      # every answer of random A × B, K = 1 to 256
│   └── hyperion_tpu_test.v       # commands in, answers out, and every mistake a host can make
├── python/                       # simulation and benchmarks
│   └── hyperion_main_v2.ipynb
├── docs/                         # architecture documentation
│   └── architecture.md
├── run_tests.sh                  # master test suite (61 tests)
├── tools/lab.py                  # the Lab: runs the tests for the website and writes a report
└── README.md
```

## How to run
```bash
# install dependencies
sudo apt-get install -y iverilog yosys

# run all 61 tests (simulation + synthesis)
./run_tests.sh all

# or pick from a menu (one test at a time, just simulation, just synthesis...)
./run_tests.sh

# run 2-layer deep inference directly
iverilog -o deep_test verilog/mac_unit.v verilog/relu_unit.v \
  verilog/bias_unit.v verilog/systolic_array_16x16.v \
  verilog/hyperion_layer.v verilog/hyperion_deep.v \
  simulation/hyperion_deep_test.v && vvp deep_test
```

## Test it without a Codespace

The **Hyperion Lab** at https://djp7.pythonanywhere.com/hyperion/lab runs these
same tests on GitHub's computers. Type the Lab key, pick **Every test** (or
paste a new version of a file under **A change**), and press **Test it on
GitHub**. A few minutes later the report shows up on the page, ready to copy,
with **waveforms** of anything that failed and a **board check** from
[hyperion-hardware](https://github.com/dpatel7-dev/hyperion-hardware) (does it fit on an Arty A7-100T, how
fast can it run, and does the virtual board still answer right). If your change passes, **Save to GitHub**
turns it into a pull request. [docs/LAB.md](docs/LAB.md) explains how it all works.

## Version history

| Version | What was added |
|---------|----------------|
| v0.1 | MAC unit + 4×4 systolic array in Verilog |
| v0.2 | SRAM on-chip memory connected |
| v0.3 | Autonomous controller state machine |
| v0.4 | Full pipeline verified, timing fixed |
| v0.5 | Full 4×4 weight matrix, correct matrix multiply |
| v0.6 | 8×8 systolic array, 64 MAC units, full pipeline |
| v0.7 | 16×16 array, ReLU, bias — complete layer formula |
| v0.8 | 2 stacked layers, 512 MACs, 296,650 gates, 17/17 tests |
| v1.9 | Transformer, GPT-2, LoRA, BF16, the Lab, the first Tang Nano 20K build |
| v2.0 | Hyperion TPU: 8×8 wave-fed systolic tile + command processor; boards moved to hyperion-hardware |

## Next steps

- [x] Build for a real FPGA board (the Arty A7-100T, in hyperion-hardware; the Tang Nano 20K came first)
- [ ] Run the TPU on the real board, and measure it
- [ ] Measure real clock speed and power consumption
- [ ] Add a third layer — go deeper
- [ ] Upgrade to BF16 precision
- [ ] Submit to Google OpenMPW for silicon fabrication

## Built with

Verilog · Python · NumPy · Yosys · Google Colab · GitHub Codespaces

---
*Hyperion is an ongoing chip design project. Goal: fabricate
real silicon through Google OpenMPW by 2027.*
