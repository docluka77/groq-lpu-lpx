# Two-chip VCS workloads

Use an unused output directory and a licensed VCS installation on PATH. Set VCS_CC and VCS_CXX to the C/C++ compilers supported by the installed VCS version. The transformer block needs NumPy, and the digits classifier also uses scikit-learn.

```sh
python3 -B benchmarks/llm_inference_rtl/run_vcs_model.py --out build/transformer_block
python3 -B benchmarks/llm_inference_rtl/run_vcs_model.py --digits --out build/digits
```

The Transformer test uses bounded INT8 coefficients and two input embeddings. It compares 21 intermediate and final 128-bit values on the double-chip schedule and checks the links, halt state and ECC shadow chip.

The digits workload trains a linear model on 1,347 training images and classifies the remaining 450, assigning 225 to each chip. Data come from the [UCI Optical Recognition of Handwritten Digits dataset](https://archive.ics.uci.edu/dataset/80/optical+recognition+of+handwritten+digits) by E. Alpaydin and C. Kaynak, distributed with scikit-learn. Each 8x8 image is pooled to 16 integer features, with one position reserved for a constant bias feature. Each MXM instruction computes ten class scores with the unused lanes padded with zeros. The program clears the accumulation register between independent images. The host takes the highest hardware score to obtain a class. The runner records the independent integer scores, streamed outputs and classification summary in the run directory.
