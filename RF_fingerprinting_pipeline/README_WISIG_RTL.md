# WiSig ManyTx CNN-LSTM training for the existing RTL

`scripts/train_wisig_manytx_rtl_cnn_lstm.py` trains the paper-shaped model used
by the current RTL pipeline:

```text
I/Q (2 channels) -> Conv1d 2->4 -> 4->8 -> 8->16 -> 16->32
                  -> one LSTM (32 input, 32 hidden)
                  -> FC 32->32 -> FC 32->150
```

Each convolution uses kernel length 15, same padding, max-pool 2, and ReLU.
The model is one-directional and has no additional vanilla RNN. The RTL FC
array has 32 physical output rows; the testbench now loads FC2 in chunks, so
it can score all 150 ManyTx transmitter classes without changing the CNN/LSTM
datapath.

## Kaggle training

Attach the WiSig dataset and run:

```python
!python /kaggle/working/train_wisig_manytx_rtl_cnn_lstm.py \
    --subset ManyTx --n-classes 150
```

The output folder `/kaggle/working/wisig_manytx_rtl_cnn_lstm/` contains:

- `quantized_weights.npz`: Q4.11 arrays and class names consumed by the RTL
  vector-preparation script.
- `preprocessing.npz`: per-channel mean/std. Apply per-signal RMS normalization
  first, then these channel statistics before sending I/Q samples to the RTL.
- `rtl_test_input_iq.npy`: one already-normalized held-out sample for an RTL run.
- `best_model.pt`, `final_model.pt`, metrics, and training history.

Download `quantized_weights.npz` and `rtl_test_input_iq.npy` from Kaggle to the
project machine, then run:

```bash
X_NPY=/path/to/rtl_test_input_iq.npy \
  ./run_full_rtl_pipeline.sh /path/to/quantized_weights.npz
```

The pipeline writes `mem/full_pipeline/class_names.json`; use it to map the
hardware's predicted class ID to the transmitter name. The testbench checks
the fixed-point pipeline against the exported Q4.11 model. This score can differ
from PyTorch's floating-point test accuracy due to quantization and RTL arithmetic.

The 150-class support reuses the existing 32-row FC array over five FC2 passes
(32 + 32 + 32 + 32 + 22). This repository's complete CNN-LSTM sequencing is a
simulation testbench; a synthesized end-to-end controller that automates those
passes would still need to be implemented for standalone hardware deployment.
