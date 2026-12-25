# FPGA Accelerator for RES Recognition -- Hardware Blocks

Implements pieces of the accelerator from:
Wu, B. et al., "Efficient FPGA Implementation of Convolutional Neural
Networks and Long Short-Term Memory for Radar Emitter Signal
Recognition," Sensors 2024, 24, 889.

Every module is validated the same way: a Python golden model computes
the expected result using the exact ap_fixed<16,5> (Q4.11) semantics
the hardware uses, and a Verilog testbench checks the RTL against it
bit-exact. Several modules also have a matching C reference model.

## Status

| Block | Paper ref | Status |
|---|---|---|
| Unified PE + systolic array (matrix-vector AND conv modes, 4-slot weight cache) | Fig. 6/7/8 | **DONE** |
| Sigmoid/tanh LUT ROM | Fig. 12 | **DONE** |
| DMA double buffer | Fig. 10 | **DONE** |
| LSTM state-update module (array + ROM + ALU + buffer, wired, one full timestep) | Fig. 11 | **DONE** |
| **Result cache** (multi-channel accumulate + max-pool + ReLU) | Fig. 9 | **DONE -- unit-tested AND integration-tested against the real array on a real conv layer** |
| Tiling controller (reuse a small array for a logically larger matrix) | -- (general infra) | Done, not needed by this specific model |
| Paper-inspired instruction fields, 9-opcode ISA, and standalone combinational decoder | Table 1 | **DECODER DONE; opcode numbers are project-defined because the paper specifies field format and operation categories, not numeric assignments** |
| Instruction-driven top-level controller FSM | Table 1 | **DONE for command fetch/decode, DATA_MOVE, completion and error handling** |
| Instruction/data/result memories + sequential address generation | Fig. 13 | **DONE as standalone blocks; not connected to pipeline** |
| PCIe user-side host interface (BAR-style transaction shim) | Fig. 13 | **DONE and standalone-tested; vendor PCIe endpoint/DMA IP not included** |
| Integrated command top (`radar_accelerator_top`) | Fig. 13 + Table 1 | **DONE for host/memory/controller path; DATA_MOVE is the only implemented ISA execution operation** |

## Directory layout
```
rtl/       radar_instruction_isa.vh, instruction_decoder.v,
           pcie_host_interface.v, radar_accelerator_top.v,
           accelerator_memories.v, sequential_address_controller.v,
           unified_pe.v, unified_systolic_array.v, lut_rom.v,
           qmac_elementwise.v, dma_double_buffer.v, tile_controller.v,
           lstm_state_update.v, result_cache.v
c_ref/     pe_fixed.c, conv_fixed.c, lut_fixed.c, dbuf_fixed.c
scripts/   gen_test_vectors.py, gen_conv_vectors.py, export_npz_layer.py,
           generate_lut_hex.py, gen_double_buffer_scenario.py,
           gen_4gate_test.py, gen_lstm_timestep_test.py, gen_lstm_2step_test.py,
           gen_result_cache_unit_test.py, gen_result_cache_integration_test.py
tb/        tb_instruction_decoder.v, tb_accelerator_memories.v,
           tb_pcie_host_interface.v, tb_radar_accelerator_top.v,
           tb_unified_mv.v, tb_unified_conv.v, tb_lut_rom.v,
           tb_double_buffer.v, tb_tile_controller.v, tb_4gate_cache.v,
           tb_lstm_state_update.v, tb_lstm_2step.v,
           tb_result_cache_unit.v, tb_result_cache_integration.v
mem/       currently-generated test vectors -- REGENERATE before each
           test; several scripts write similarly-named files into this
           same shared folder
```

## Instruction decoder (`rtl/instruction_decoder.v`) -- standalone block

The decoder extracts the paper's 64-bit instruction fields and produces
one-hot control outputs for the nine operation categories described in the
paper. The paper gives the field positions and operation categories, but not
numeric opcode assignments; this project assigns IDs `1` through `9` and
reserves ID `0` and bit 0. It is combinational and does not connect to or
sequence any datapath blocks.

Run its independent testbench from the project root:

```bash
mkdir -p build
iverilog -g2012 -Irtl -o build/tb_instruction_decoder.out \
  rtl/instruction_decoder.v tb/tb_instruction_decoder.v
vvp build/tb_instruction_decoder.out
```

The testbench checks all nine opcodes, field extraction, invalid opcodes,
reserved-bit rejection, and the invalid-cycle bubble.

## Instruction, data, and result memories (`rtl/accelerator_memories.v`)

This standalone memory block provides three independent synchronous-read
memories with write ports, read-valid pulses, and per-memory address-error
flags. The default depths are 256 64-bit instructions and 4096 Q4.11 words
each for data and results. Address widths follow the 17-bit source-address
field; the default depths can be changed through module parameters. Memory
contents are not reset, so a host or testbench must write a location before
reading it. A same-address read/write returns the old word.

`rtl/sequential_address_controller.v` provides a reusable burst address
counter driven by a starting word address, operand word count, and an
`advance` handshake. It rejects zero-length and address-wrapping commands.
The memory block is also instantiated by the PCIe user-side host interface
below. The burst counter is independently tested and is also used by the
integrated command top; it is not connected to the CNN-LSTM inference datapath.

Run the independent memory/address-control testbench from the project root:

```bash
mkdir -p build
iverilog -g2012 -o build/tb_accelerator_memories.out \
  rtl/accelerator_memories.v rtl/sequential_address_controller.v \
  tb/tb_accelerator_memories.v
vvp build/tb_accelerator_memories.out
```

It checks instruction/data/result write-read behavior, out-of-range
accesses, sequential addresses, last-word and completion signaling, and
invalid burst commands.

## PCIe host interface (`rtl/pcie_host_interface.v`)

This portable RTL is the **user-side interface behind a PCIe endpoint**. It
accepts decoded single-beat read/write transactions, exposes control/status
registers, writes host-uploaded instructions and input words into local
memories, provides the controller-side instruction fetch and compute-side
data/result ports, and returns result words to the host. The BAR-style address
map and transaction interface are documented at the top of the RTL file.

The actual PCIe link, enumeration, TLP packetization, and DMA engine require
the target FPGA vendor's PCIe endpoint IP and are not implemented by this
portable block. The testbench simulates transactions at the endpoint's
user-facing request interface; it does not claim a physical PCIe link test.
The host interface is not connected to the full inference pipeline.

Run its independent testbench from the project root:

```bash
mkdir -p build
iverilog -g2012 -o build/tb_pcie_host_interface.out \
  rtl/accelerator_memories.v rtl/pcie_host_interface.v \
  tb/tb_pcie_host_interface.v
vvp build/tb_pcie_host_interface.out
```

The test checks instruction/data upload, instruction fetch, result return,
start/status registers, busy handling, error reporting, and status clearing.

## Integrated top level and controller evaluation

`rtl/radar_accelerator_top.v` connects the PCIe user-side transaction shim,
instruction/data/result memories, instruction decoder, burst address
controller, and controller FSM. The project-defined `DATA_MOVE` instruction
copies signed 16-bit words from data memory to result memory. The project
convention uses an all-zero instruction as the program terminator. The move
instruction stores its destination word address in `function_code[16:0]`, its
word count in `operand_length`, and its source word address in `source_address`.
These execution details are project conventions because the paper does not
publish a numeric ISA encoding or complete field semantics.

The top-level test uploads a short program and three data words through the
host transaction interface, starts the controller, verifies result readback,
and checks that an unimplemented compute opcode raises the error status. It
tests digital RTL behavior only. It is not a physical PCIe link test, FPGA
timing/area/power evaluation, or end-to-end CNN-LSTM inference run. Other
instruction IDs currently decode but return an unsupported-operation error;
the existing systolic-array, result-cache, and LSTM datapaths have not been
attached to this command FSM.

Run the integrated test from the project root:

```bash
mkdir -p build
iverilog -g2012 -Wall -Irtl -o build/tb_radar_accelerator_top.out \
  rtl/accelerator_memories.v rtl/sequential_address_controller.v \
  rtl/instruction_decoder.v rtl/pcie_host_interface.v \
  rtl/radar_accelerator_top.v tb/tb_radar_accelerator_top.v
vvp build/tb_radar_accelerator_top.out
```

## Result cache (`rtl/result_cache.v`) -- Figure 9 / Eq. 8, complete

Accumulates a conv layer's per-input-channel systolic-array outputs
into a per-position RAM (read-modify-write, one bank per output row/
kernel), and once the LAST input channel's contribution lands, applies
max-pooling (kernel size = `POOL_SIZE`, default 2 matching the paper)
and optional ReLU in a single streaming pass (no second RAM-read pass
needed -- a small per-row pending-value register holds the not-yet-
paired half of each pool group).

**Tested at two levels**, since this module has to work both alone and
wired to the real array:

### 1. Unit test (`tb_result_cache_unit.v`) -- accumulate/pool/ReLU logic in isolation
Synthetic per-channel partial sums (no array involved), covering:
- baseline: 2 rows, 3 channels, pool=2, ReLU on
- **edge case: 1 input channel** (`is_first_channel` and `is_last_channel`
  both true simultaneously) -- this is the case that actually exercises
  the pooling control path from the very first cycle and caught a real
  bug (see below)
- ReLU disabled, 4 rows, 4 channels, larger depth

```bash
cd scripts
python3 gen_result_cache_unit_test.py --rows 2 --depth 8 --channels 3 --pool_size 2 --relu 1 --seed 0 --out_dir ../mem
cd ../tb
iverilog -g2012 -o sim.out ../rtl/result_cache.v tb_result_cache_unit.v
vvp sim.out   # -> "ALL 2 x 4 POOLED VALUES PASS (result cache unit test)"
```

### 2. Integration test (`tb_result_cache_integration.v`) -- the real thing
The ACTUAL `unified_systolic_array` (conv mode) streams a REAL conv
layer's convolution output, one input channel at a time, DIRECTLY into
`result_cache` (continuous-assign wiring between the two RTL modules,
not testbench-mediated) -- checked against a Python golden model that
simulates the same two-stage pipeline (cycle-accurate array simulation
+ accumulate + pool + ReLU) on real trained weights. This is the first
test in the project that wires the array and a second compute block
together and validates the *assembly*, not just each piece alone.

Verified on:
- conv0 (2 in channels, 4 out channels, kernel=15) -- the paper's
  actual first conv layer
- a single-input-channel slice of conv0 (isolates the `is_first ==
  is_last` edge case in the real RTL-to-RTL wiring, not just the
  synthetic unit test)
- conv1 (4 in channels, 8 out channels) -- larger scale, catches
  parameterization bugs the smaller test doesn't exercise

```bash
cd scripts
python3 gen_result_cache_integration_test.py --npz path/to/quantized_weights.npz \
    --layer conv0 --n_samples 40 --pool_size 2 --relu 1 --out_dir ../mem
cd ../tb
iverilog -g2012 -o sim.out ../rtl/unified_pe.v ../rtl/unified_systolic_array.v ../rtl/result_cache.v tb_result_cache_integration.v
vvp sim.out   # -> "ALL 4 x 13 POOLED VALUES PASS (array + result_cache INTEGRATION, real conv0 layer)"
```

For a larger layer (e.g. conv1), regenerate with `--layer conv1` and
edit `ROWS`, `C_IN`, `N_SAMPLES` at the top of a copy of the testbench
to match (the script prints the exact values to use).

**Important documented simplification -- bias**: the paper's systolic
array adds bias once per convolution pass. If every input channel's
array pass ALSO added the layer's bias, it would be double-counted
once channels are summed in result_cache. This test zeroes array bias
for all channel passes (consistent with the earlier standalone conv
array test). Correctly wiring a layer's real bias into this pipeline
-- e.g. having result_cache initialize its accumulator to `bias[row]`
on the first channel instead of 0, with the array's own bias input
tied to 0 during conv-mode channel passes -- is a design decision for
the not-yet-built controller, not resolved here.

## Known bugs found and fixed during bring-up

1. **Verilog concatenation is always unsigned.** `{1'b1, MIN_VAL}` is
   unsigned even when both operands are signed -- broke a saturation
   comparison. Fix: wrap both sides in `$signed(...)`.
2. **Rounding convention mismatch.** `numpy.round()` is round-half-to-
   even; the hardware is round-half-up. Fix: use
   `floor(x*scale + 0.5)` in the Python golden generators.
3. **Self-shadowing `$fscanf` loop variable** (made twice, in two
   different testbenches). Reusing the loop counter to also hold
   `$fscanf`'s return value resets the counter every iteration. Always
   give `$fscanf` its own dedicated variable.
4. **Nonblocking-assignment-after-clock-edge timing bug.** Driving an
   input with `<=` AFTER `@(posedge clk)` means the DUT captures the
   PREVIOUS cycle's value at that edge. Fix: assign stimulus with
   BLOCKING assignment BEFORE the clock edge -- EXCEPT see bug #9,
   which is the counter-example to a blanket "always do this."
5. **RTL/golden-model memory-initialization mismatch.** Python assumed
   zero-initialized RAM; Verilog `reg` arrays default to `X`. Fix:
   explicitly zero-initialize RTL memory banks in simulation.
6. **Whole-array continuous assignment is invalid Verilog.**
   `assign c_out = c_state;` where both are UNPACKED arrays silently
   produced `X`/garbage instead of an elaboration error. Fix: assign
   element-by-element via a `generate` loop.
7. **Systematic 1-cycle-early read across an ISS/CAP register-access
   pattern** in `lstm_state_update.v`'s FSM (8 places) -- presenting an
   input and transitioning to "capture" on the SAME edge means the
   downstream registered module (ROM, ALU) captures using the pre-edge
   (stale) input. Fixed by inserting an explicit wait state between
   every issue and its capture.
8. **Un-triggered async reset in simulation.** `reg rst_n = 0;`'s
   initial VALUE does not reliably count as a `negedge rst_n` EVENT --
   a register that only initializes inside `if (!rst_n)`, with no
   separate `initial` block, can start as `X` and stay that way
   through an entire `0 -> ... -> 1` reset sequence (there's never an
   actual falling edge). Harmless for pure datapath registers that get
   overwritten by real data before anything checks them, but a CONTROL
   register (like `result_cache.v`'s `pool_cnt`) checked on the very
   first processed cycle produces an immediately wrong decision (`X`
   compared with `<` evaluates false, silently taking the wrong
   branch). Fix: give control-state registers an explicit `initial`
   value, don't rely solely on the async-reset branch.
9. **Testbench zero-delay stimulus race with the DUT's own clocked
   block on the SAME edge.** Setting real stimulus via blocking
   assignment IMMEDIATELY (zero delay) after the reset sequence's last
   `@(posedge clk)` can race with another always block (in the DUT)
   ALSO sensitive to that exact edge -- the DUT can see the "first"
   real data one edge earlier than intended. Harmless when the extra
   early trigger lands during a non-critical phase (silently masked in
   an original multi-channel result-cache test), visibly wrong when it
   strikes a control-decision cycle (surfaced by the single-channel
   edge case). Fix: insert a small settling delay (`#1`) between reset
   completion and the first real stimulus assignment. NOTE this seems
   to contradict bug #4's fix (blocking-before-edge) -- both are
   correct in their own context: #4 is about STEADY-STATE per-cycle
   stimulus during a loop; #9 is specifically about the ONE transition
   moment from reset to real data, which needs its own care regardless
   of which assignment style the surrounding loop uses.
10. **RTL-to-RTL timing differs from testbench-to-RTL timing.** A
    testbench reading a DUT's registered output via a post-edge `#1`
    delay correctly sees the value freshly computed BY that edge. But
    when a SECOND RTL module (not a testbench) reads that same output
    via a continuous `assign` wire, its own clocked always block --
    evaluating on that SAME edge -- sees the PRE-edge (one-cycle-stale)
    value instead, per standard Verilog nonblocking-assignment
    scheduling (all always blocks triggered by one edge use pre-edge
    values of everything they read; updates apply simultaneously
    afterward). Found wiring `unified_systolic_array`'s conv-mode
    output directly into `result_cache`: presenting `x_stream(t)` and
    asserting `result_cache`'s `in_valid`/`in_addr` for that same
    position on the SAME edge caused `result_cache` to receive the
    PREVIOUS position's array output paired with the CURRENT position's
    address. Fixed by delaying the consumer module's control signals by
    exactly one extra loop iteration relative to the producer's input.
11. **Hardcoded per-index continuous assignments don't scale with a
    parameter.** `assign rc_in_data[0]=arr_y_out[0]; [1]=...; [2]=...;
    [3]=...;` (written by hand for a 4-row test) silently left indices
    4-7 permanently undriven (`X`) when testing an 8-row layer -- no
    error, just wrong results for exactly the rows beyond the original
    count. Fix: use a `generate`/`genvar` loop instead of manually
    enumerated per-index assigns for anything that scales with a
    module parameter.

Bugs #4, #7, #9, and #10 are all variations on the same underlying
theme -- getting the relative timing right between something that
changes and something that reads the result, and specifically the
difference between testbench-observes-DUT timing (which has the
freedom of an extra `#1` delay) and DUT-observes-DUT timing (which
does not) -- worth internalizing as one general category rather than
four unrelated one-offs.

## What's still not built
- **Full inference control**: connect the CNN/LSTM/FC compute blocks to the
  controller and define the per-layer command sequence, tensor dimensions,
  weight/bias loading, and completion behavior. The top-level FSM currently
  executes only `DATA_MOVE`.
- **Physical PCIe and FPGA evaluation**: vendor endpoint/DMA integration,
  timing closure, resource utilization, power, and board measurements require
  a target FPGA and are outside the current RTL simulation.

The compute blocks are implemented and tested, and the host/memory command
shell now has an independent simulation. The full CNN-LSTM still runs under
the existing testbench sequencing; the new top does not yet drive those
compute blocks as one autonomous inference accelerator.
