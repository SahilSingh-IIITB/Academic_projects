#!/usr/bin/env bash
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
NPZ="${1:-weights/quantized_weights.npz}"
SIGNAL="${SIGNAL:-cw}"
N_SAMPLES="${N_SAMPLES:-500}"
SEED="${SEED:-0}"
X_NPY="${X_NPY:-}"
NUM_CLASSES="$(python3 -c 'import numpy as np,sys; print(np.load(sys.argv[1])["fc2_b"].shape[0])' "$NPZ")"

echo "========================================"
echo "1. GENERATING Q4.11 RTL VECTORS"
echo "========================================"
if [ -n "$X_NPY" ]; then
  python3 scripts/prepare_full_rtl_vectors.py --npz "$NPZ" --out mem/full_pipeline --x_npy "$X_NPY"
else
  python3 scripts/prepare_full_rtl_vectors.py --npz "$NPZ" --out mem/full_pipeline --signal "$SIGNAL" --n_samples "$N_SAMPLES" --seed "$SEED"
fi

echo
echo "========================================"
echo "2. CHECKING GENERATED MEMORY LAYOUT"
echo "========================================"
python3 scripts/check_full_pipeline_package.py --npz "$NPZ"
echo
echo "========================================"
echo "3. COMPILING ALL RTL + FULL PIPELINE TB"
echo "========================================"
mkdir -p build
iverilog -g2012 -Wall ${FAST:+-DFAST_CNN} -Ptb_full_pipeline.NUM_CLASSES="$NUM_CLASSES" -o build/full_pipeline.out \
  rtl/unified_pe.v \
  rtl/unified_systolic_array.v \
  rtl/result_cache.v \
  rtl/lut_rom.v \
  rtl/qmac_elementwise.v \
  rtl/dma_double_buffer.v \
  rtl/lstm_state_update.v \
  tb/tb_full_pipeline.v

echo
echo "========================================"
echo "4. RUNNING CYCLE-LEVEL RTL PIPELINE"
echo "========================================"
vvp build/full_pipeline.out
