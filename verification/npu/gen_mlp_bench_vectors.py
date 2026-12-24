#!/usr/bin/env python3
"""VestaRV: write the vector files of hdl/common/tb/NPU_tb.vhd.

The inputs and weights are the chip-format set in verification/isa/tests/periph/NPU_data,
rounded to the fewer fraction bits of the bench. The expected outputs come from npu_golden_model.

usage: gen_mlp_bench_vectors.py <chip inputs> <chip weights> <out inputs> <out weights> <out expected>
"""
import sys

from npu_golden_model import think_layer
from validate_mlp import (
    CONFIGS, LAYER1_AEN, LAYER1_BEN, LAYER1_NI, LAYER1_NN, LAYER1_NWEIGHTS,
    LAYER2_AEN, LAYER2_BEN, LAYER2_NI, LAYER2_NN, read_int_list,
)

CHIP = CONFIGS['chip']
BENCH = CONFIGS['bench']


def rescale(raw, m_bits):
    """Round to the bench fraction bits and saturate to a signed value with m_bits integer bits."""
    value = round(raw / 2 ** (CHIP['n'] - BENCH['n']))
    limit = 2 ** (m_bits + BENCH['n'])
    return max(-limit, min(limit - 1, value))


def network(x, weights):
    """The two layers of the network for one input."""
    hidden, _ = think_layer(
        [x], weights[:LAYER1_NWEIGHTS], ni=LAYER1_NI, nn=LAYER1_NN, ben=LAYER1_BEN, aen=LAYER1_AEN,
        x_m=BENCH['x_m'], w_m=BENCH['w_m'], y_m=BENCH['y_m'], n_bits=BENCH['n'], rho=BENCH['rho'])
    out, _ = think_layer(
        hidden, weights[LAYER1_NWEIGHTS:], ni=LAYER2_NI, nn=LAYER2_NN, ben=LAYER2_BEN, aen=LAYER2_AEN,
        x_m=BENCH['x_m'], w_m=BENCH['w_m'], y_m=BENCH['y_m'], n_bits=BENCH['n'], rho=BENCH['rho'])
    return out[0]


def write_ints(path, values):
    with open(path, 'w') as f:
        f.writelines('%d\n' % v for v in values)


def main():
    chip_inputs, chip_weights, out_inputs, out_weights, out_expected = sys.argv[1:]
    inputs = [rescale(v, BENCH['x_m']) for v in read_int_list(chip_inputs)]
    weights = [rescale(v, BENCH['w_m']) for v in read_int_list(chip_weights)]
    write_ints(out_inputs, inputs)
    write_ints(out_weights, weights)
    write_ints(out_expected, [network(x, weights) for x in inputs])


if __name__ == '__main__':
    main()
