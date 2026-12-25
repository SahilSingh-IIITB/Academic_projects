# Full Pipeline RTL Verification - v7

This package runs the COMPLETE simulation pipeline in one invocation:

I/Q -> Conv0 -> Conv1 -> Conv2 -> Conv3 -> LSTM -> FC1 -> FC2 -> argmax

## Important design choice

The original core RTL arithmetic/dataflow is preserved from the baseline project:
- `rtl/unified_pe.v` unchanged
- `rtl/unified_systolic_array.v` unchanged except the already-approved physical 32x64 instantiation parameters in the testbench
- `rtl/lstm_state_update.v` unchanged
- `rtl/result_cache.v` unchanged
- `rtl/qmac_elementwise.v` unchanged
- `rtl/lut_rom.v` unchanged

`tile_controller.v` is retained as a standalone project block but is NOT compiled or instantiated by the full-pipeline testbench because the active full-pipeline path uses the physical 32x64 unified array directly.

The only RTL cleanup is the safe address-width handling in `dma_double_buffer.v` for `DEPTH=1`; this removes the known width warning without changing its intended behavior.

## Verification behavior

The testbench intentionally DOES NOT stop on a mismatch.

At every stage:
1. Hardware/RTL is executed.
2. Hardware output is printed against the expected Python Q4.11 result.
3. Hardware output is carried into the next stage.
4. The next stage therefore processes the actual preceding RTL result.

This means the simulation always reaches FC2 and prints the actual final hardware result, even if Conv/LSTM/FC stages are not bit-exact.

The testbench also writes:
`build/full_pipeline_report.txt`

The final report contains:
- per-stage PASS/MISMATCH
- representative hardware vs expected values
- expected FC2 logits and class
- actual RTL FC2 logits and class_id
- total mismatch count

## Run

```bash
chmod +x run_full_rtl_pipeline.sh
./run_full_rtl_pipeline.sh
```

## Note about FC1

The existing RTL path does not contain a separate FC1 ReLU block. This package does not insert one because the request is to preserve the original RTL logic. Therefore the actual FC1 output is passed directly to FC2.
