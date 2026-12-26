# Editing the architecture figures

[Read the guide](../ARCHITECTURE.md) · [Download the vector PDF](architecture.pdf)

| Plate | Source data | Editable SVG | GitHub preview |
|---|---|---|---|
| Chip integration and stream registers | [soc.json](specs/soc.json) | [soc.svg](soc.svg) | [soc.png](soc.png) |
| Slice instruction and timing example | [schedule.json](specs/schedule.json) | [schedule.svg](schedule.svg) | [schedule.png](schedule.png) |
| Registered INT8 matrix datapath | [mxm.json](specs/mxm.json) | [mxm.svg](mxm.svg) | [mxm.png](mxm.png) |
| Compiler and programmable cluster | [cluster.json](specs/cluster.json) | [cluster.svg](cluster.svg) | [cluster.png](cluster.png) |
| Measured setup paths | [timing.json](specs/timing.json) | [timing.svg](timing.svg) | [timing.png](timing.png) |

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


## GitHub previews

The READMEs and architecture guide embed 2,000-pixel PNGs, with the original SVGs retained above. The [text map](../ARCHITECTURE.md#evidence-map) also works when the image host is unreachable. Regenerate after any SVG change on Linux with the same librsvg and Cairo dependencies as the PDF exporter.

```bash
python3 -B docs/figures/export_png.py
python3 -B docs/figures/export_png.py --check
```

The byte comparison uses the local fonts and rendering libraries. Output may vary across machines. Review the images at README width when changing the rendering environment.

### Delivery and versioning

The GitHub pages embed the public PNGs from [asset revision 1434931](https://github.com/docluka77/groq-lpu-lpx/commit/14349315f8f464a122587445eba8a2fff5743ffd) via jsDelivr. GitHub can proxy those URLs independently of the repository raw-file service. The table above uses repository-relative links so the sources remain usable in a checkout.

To publish a change, commit the generated assets first. Verify the public PNG and PDF bytes against the repository. Update the pinned asset commit in both READMEs and `docs/ARCHITECTURE.md` together. Keep the RTL revision and the physical measurement revision separate from this asset identifier.
