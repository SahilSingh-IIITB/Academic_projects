# Full RTL Radar Classifier — NPZ-weighted end-to-end simulation

This package contains the **actual RTL source files** used in the earlier
block-level work, the uploaded trained `.npz` model, all individual
verification testbenches/scripts, and a new cycle-level integration
Testbench that sequences the existing hardware blocks as one classifier.

## 1. What is included

```text
full_rtl_radar_classifier/
├── weights/
│   └── quantized_weights.npz       # your uploaded trained model
├── rtl/
│   ├── unified_pe.v
│   ├── unified_systolic_array.v
│   ├── result_cache.v
│   ├── lut_rom.v
│   ├── qmac_elementwise.v
│   ├── dma_double_buffer.v
│   ├── lstm_state_update.v
│   └── tile_controller.v
├── tb/
│   ├── tb_full_pipeline.v          # NEW end-to-end RTL pipeline TB
│   └── ... all previous block TBs ...
├── scripts/
│   ├── prepare_full_rtl_vectors.py # NPZ -> RTL memories + golden outputs
│   ├── run_full_pipeline.py        # hardware-faithful Python reference
│   └── ... all previous vector generators ...
├── mem/full_pipeline/              # generated from the NPZ
├── c_ref/                           # previous C references
└── run_full_rtl_pipeline.sh
```

The `.npz` in `weights/` is the uploaded file supplied for this build. Its
SHA-256 is:

```text
3185037231c003b0794816ecb0fe0bb16ccbbd0b38db09a9f9e9a60cb7fb0807
```

## 2. What the full RTL simulation does

The testbench drives the real Verilog blocks in this order:

```text
I/Q input
   ↓
CONV0  (2 → 4, kernel 15, pool 2, ReLU)
   ↓
CONV1  (4 → 8, kernel 15, pool 2, ReLU)
   ↓
CONV2  (8 → 16, kernel 15, pool 2, ReLU)
   ↓
CONV3  (16 → 32, kernel 15, pool 2, ReLU)
   ↓
LSTM   (32 input → 32 hidden)
   ↓
FC1    (32 → 32, ReLU)
   ↓
FC2    (32 → number of classes; outputs are evaluated in 32-row chunks)
   ↓
argmax
```

For the default 500-sample CW test, the trained model's same-padded convolution
layers preserve length before each 2x pool, giving these tensor sizes:

```text
Conv0: 4  x 250
Conv1: 8  x 125
Conv2: 16 x 62
Conv3: 32 x 31
LSTM : 31 timesteps
```

### Important weight/bias detail

The `.npz` is not merely present for reference. `prepare_full_rtl_vectors.py`
reads its Conv/LSTM/FC weights and LUTs and writes the actual hexadecimal
memory files used by the Verilog testbench.

For convolution, the real bias is applied by the systolic array only on the
first input-channel pass; subsequent channel passes use zero bias. The result
cache then accumulates the channel contributions. This prevents bias from
being added once per input channel.

The LSTM uses the four trained gate matrices/biases in the RTL's four-slot
weight cache. The LUT files are generated from the NPZ LUT arrays.

## 3. Where to put the NPZ

The included model is already here:

```text
weights/quantized_weights.npz
```

If you replace it with another model, keep that filename and run:

```bash
./run_full_rtl_pipeline.sh
```

Or specify another path:

```bash
./run_full_rtl_pipeline.sh /path/to/your/quantized_weights.npz
```

The model must contain:

```text
conv0_w, conv0_b
conv1_w, conv1_b
conv2_w, conv2_b
conv3_w, conv3_b
lstm_wih, lstm_whh, lstm_b
fc1_w, fc1_b
fc2_w, fc2_b
sigmoid_lut, tanh_lut
```

## 4. Install/run requirements

You need Python 3 + NumPy and Icarus Verilog (`iverilog`, `vvp`).

From the package root:

```bash
./run_full_rtl_pipeline.sh
```

Default test:

```text
signal = CW
samples = 500
seed = 0
weights = weights/quantized_weights.npz
```

The script first regenerates all memory files from the NPZ, then compiles all
RTL sources plus `tb/tb_full_pipeline.v`, then runs the cycle-level simulation.

## 5. Built-in waveform inputs

The signal generator supports all six waveform kinds in `radar_signals.py`:
`cw`, `bfsk`, `bpsk`, `qpsk`, `lfm`, and `nlfm`. Run one RTL classification
at a time by setting `SIGNAL`:

```bash
SIGNAL=bpsk bash ./run_full_rtl_pipeline.sh
SIGNAL=qpsk bash ./run_full_rtl_pipeline.sh
SIGNAL=lfm  bash ./run_full_rtl_pipeline.sh
SIGNAL=nlfm bash ./run_full_rtl_pipeline.sh
```

Run the four requested waveforms sequentially and save a separate full log and
golden summary for each run:

```bash
bash ./run_radar_signal_suite.sh
```

The suite uses 500 samples and seed 0 by default, and writes results under
`build/signal_runs/`. Override the sample count or seed as needed:

```bash
N_SAMPLES=400 SEED=7 bash ./run_radar_signal_suite.sh
```

For any single run, the NPZ path can be supplied as the first argument, and
`N_SAMPLES` and `SEED` can also be set in the environment:

```bash
SIGNAL=qpsk N_SAMPLES=500 SEED=0 bash ./run_full_rtl_pipeline.sh /path/to/quantized_weights.npz
```

Each run regenerates `mem/full_pipeline/` for that waveform before simulating.
The suite copies each run's simulator output and golden summary into
`build/signal_runs/` so later runs do not overwrite the results. The class
prediction comes from the supplied trained model; a synthetic waveform label
does not guarantee that the model will predict the same class. `FULL PIPELINE
PASS` means the RTL agrees with the Q4.11 golden vectors for that input.

## 6. Expected successful output format

The end of the simulation is designed to look like:

```text
========================================
FULL RTL RADAR CLASSIFIER
========================================
Conv0 : PASS
Conv1 : PASS
Conv2 : PASS
Conv3 : PASS
LSTM  : PASS
FC1   : PASS
FC2   : PASS

logit[0] = ...
logit[1] = ...
logit[2] = ...
logit[3] = ...
logit[4] = ...
logit[5] = ...

Predicted class = ...
class_id = ...

FULL PIPELINE PASS
========================================
```

The exact logits/class are calculated from the included NPZ and selected
input signal. They are **not hard-coded** in the testbench.

## 7. What counts as PASS

Each PASS is a comparison between the actual RTL output and the corresponding
Q4.11 golden result generated from the same NPZ:

- Conv0/1/2/3: real `unified_systolic_array` + real `result_cache`
- LSTM: real `lstm_state_update`, including its internal systolic array,
  LUT ROM, qMAC elementwise unit and DMA double buffer
- FC1/FC2: real `unified_systolic_array` in matrix-vector mode
- final class: argmax of the real RTL FC2 outputs

The testbench stops at the first failing stage and prints mismatching values.

## 8. Important architectural scope

This is a **full cycle-level simulation pipeline**, but its sequencing is
performed by the testbench. A separate synthesizable command FSM and
`radar_accelerator_top` now connect the PCIe user-side transaction shim,
instruction/data/result memories, decoder, and burst address generator. That
top implements the project-defined `DATA_MOVE` command and is tested
independently; it does not yet control the CNN-LSTM inference datapaths.
Other decoded ISA operations need defined execution semantics and compute
control. The target-vendor PCIe endpoint/DMA IP is also not included.

The standalone PCIe shim models the BAR/user transaction boundary and can be
tested without a physical PCIe link. A board build still needs the vendor
endpoint and the controller that connects its memory/control ports to the
inference datapath.

## 9. If the simulation fails

Do not change all RTL blocks at once. The failure message identifies the first
stage. Use that stage's existing standalone testbench in `tb/` to isolate it.

Examples:

```bash
iverilog -g2012 -o sim.out rtl/unified_pe.v rtl/unified_systolic_array.v tb/tb_unified_conv.v
vvp sim.out
```

or:

```bash
iverilog -g2012 -o sim.out rtl/unified_pe.v rtl/unified_systolic_array.v \
  rtl/lut_rom.v rtl/qmac_elementwise.v rtl/dma_double_buffer.v \
  rtl/lstm_state_update.v tb/tb_lstm_state_update.v
vvp sim.out
```

No waveform dump is enabled by default, so the full pipeline does not create a
large VCD. Add `$dumpfile/$dumpvars` to `tb_full_pipeline.v` only when a failing
stage needs waveform debugging.

## Physical systolic-array configuration

The unified physical array is standardized at **32 rows × 64 columns (2048 PEs)**.
The 64-column width is used directly by the LSTM and FC matrix-vector operations.
For the CNN, the same 32×64 physical array is reused, but only columns 0..14 are
active for the 15-tap convolution kernel; the output tap is taken at column 14,
so the wider array does not add 49 cycles of convolution latency.

The tile controller defaults to the same 32×64 physical array for tiled
matrix-vector workloads. It remains a separate controller block; the current
end-to-end testbench directly sequences the unified array for CNN/LSTM/FC and
does not claim that the tile-controller FSM is the autonomous top-level
controller.

## Memory layout

All end-to-end generated memories live in exactly one directory:

```text
mem/full_pipeline/
```

There is no second `mem/full` or parent-directory copy used by the full pipeline.
The run script changes to the project root before simulation, so `$readmemh` paths
are deterministic.

## Deterministic run

Run from the project root:

```bash
chmod +x run_full_rtl_pipeline.sh
./run_full_rtl_pipeline.sh
```

The wrapper first regenerates the NPZ-derived memories, then runs
`scripts/check_full_pipeline_package.py`. That check verifies the exact word
counts, the single `mem/full_pipeline/` memory root, and the 32×64 array
configuration before Icarus is invoked. The simulator is run from the project
root so the `$readmemh` paths do not depend on the caller's current directory.

## 32x64 + streaming-TB fixes

The current package uses a physical 32x64 unified systolic array (2048 PEs). For CNN mode only columns 0..14 are active for the paper's K=15 convolution; the remaining columns are physically present but are not part of the CNN result path.

The full-pipeline testbench was corrected so that:
- CNN input samples are streamed on consecutive clock cycles with no inserted zero cycles.
- The registered systolic output is handed to the result cache with the correct one-cycle timing.
- The final convolution window is explicitly flushed into the result cache.
- The testbench generates a real low-going reset pulse so asynchronous-reset RTL blocks are initialized deterministically in simulation.
- `unified_pe.v` also initializes its output registers to zero for deterministic simulation startup.
- Full-pipeline memory paths remain rooted at `mem/full_pipeline`.

These changes address the previous `got=xxxx` / `got 0 pooled outputs` failure. A simulator run is still required to establish numerical PASS/FAIL because the packaging environment does not include Icarus Verilog.
