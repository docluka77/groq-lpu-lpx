# Editing the architecture figures

[Read the guide](../ARCHITECTURE.md) · [Download the vector PDF](architecture.pdf)

| Plate | Source data | Editable SVG |
|---|---|---|
| Chip integration and stream registers | [soc.json](specs/soc.json) | [soc.svg](soc.svg) |
| Slice instruction and timing example | [schedule.json](specs/schedule.json) | [schedule.svg](schedule.svg) |
| Registered INT8 matrix datapath | [mxm.json](specs/mxm.json) | [mxm.svg](mxm.svg) |
| Compiler and programmable cluster | [cluster.json](specs/cluster.json) | [cluster.svg](cluster.svg) |
| Measured setup paths | [timing.json](specs/timing.json) | [timing.svg](timing.svg) |

Edit the FigureSpec node lists for labels, dimensions and positions. [render.py](render.py) draws the additional hardware-specific geometry, including the adder tree, registered links, bit widths and space-time grid. A node position is its center in a 1,000-unit-wide canvas. The SVGs have a white background, live text, titles and descriptions. They use no scripts, hosted fonts or external bitmaps.

From the repository root with Python 3.8 or newer, rebuild or check all five SVGs.

```bash
python3 -B docs/figures/render.py
python3 -B docs/figures/render.py --check
```

On the engineering branch, verify every plotted slack against the selected OpenROAD record. The JSON stores picoseconds and the chart rounds to three decimal places in nanoseconds.

```bash
python3 -B docs/figures/render.py --check --measurements synth/dc_fm_openroad/ppa_measured.json
```

The PDF is a publication copy of the five SVGs in table order. Regenerate it with [export_pdf.py](export_pdf.py) on Linux with librsvg 2 and Cairo 1.16 or newer. Inspect the result at page width before committing.

```bash
python3 -B docs/figures/export_pdf.py
```
