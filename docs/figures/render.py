#!/usr/bin/env python3
"""Build the GitHub architecture plates from the FigureSpec node lists.

Only the Python standard library is required. Coordinates use SVG units.
Specialized layers (registered links, space-time plot, adder tree and
directed STA paths) are generated here so every instance stays aligned.
"""
import argparse
import json
from math import hypot
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
INK, MUTED, RULE = '#132C42', '#40586D', '#C5D2DC'
PAPER, WASH = '#FFFFFF', '#F2F6F9'
BLUE, TEAL, AMBER, VIOLET = '#235D99', '#006F68', '#A14A0D', '#64469B'
PALE = {INK: WASH, TEAL: '#DDF4EE', BLUE: '#E3EEFB', AMBER: '#FFF0D7',
        VIOLET: '#EFE9FB'}
FONT = 'Arial, Liberation Sans, Helvetica, sans-serif'


def fmt(value):
    return f'{value:.3f}'.rstrip('0').rstrip('.')


class Plate:
    def __init__(self, spec):
        self.spec = spec
        self.w, self.h = (spec['canvas'][k] for k in ('width', 'height'))
        self.out = [
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.w}" height="{self.h}" '
            f'viewBox="0 0 {self.w} {self.h}" role="img" aria-labelledby="title desc" '
            f'font-family="{FONT}">',
            '<title id="title">' + escape(spec['title']) + '</title>',
            '<desc id="desc">' + escape(spec['description']) + '</desc>']
        self.rect(0, 0, self.w, self.h, PAPER)
        self.nodes = {n['id']: n for n in spec['nodes']}
        assert len(self.nodes) == len(spec['nodes'])
        self.drawn = set()

    def rect(self, x, y, w, h, fill=PAPER, stroke='none', sw=1.5, r=0):
        assert 0 <= x <= self.w-w and 0 <= y <= self.h-h, (x, y, w, h)
        self.out.append(f'<rect x="{fmt(x)}" y="{fmt(y)}" width="{fmt(w)}" '
                        f'height="{fmt(h)}" rx="{r}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>')

    def text(self, x, y, value, fs=16, c=INK, bold=False, anchor='middle'):
        assert 0 <= x <= self.w and 0 < y < self.h
        weight = 'bold' if bold else 'normal'
        self.out.append(f'<text x="{fmt(x)}" y="{fmt(y)}" font-size="{fs}" '
                        f'fill="{c}" text-anchor="{anchor}" font-weight="{weight}">'
                        f'{escape(str(value))}</text>')

    def dot(self, x, y, r, fill=INK, stroke='none', sw=1.6):
        self.out.append(f'<circle cx="{fmt(x)}" cy="{fmt(y)}" r="{r}" '
                        f'fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>')

    def link(self, pts, c=INK, sw=2, arrow=True, dash='', tip=8):
        pts = list(pts)
        if arrow:
            (x, y), (u, v) = pts[-2:]
            length = hypot(u-x, v-y)
            a, b = (u-x)/length*tip, (v-y)/length*tip
            pts[-1] = (u-a*.8, v-b*.8)
            corners = [(u, v), (u-a+b*.58, v-b-a*.58), (u-a-b*.58, v-b+a*.58)]
            poly = ' '.join(f'{fmt(p)},{fmt(q)}' for p, q in corners)
            self.out.append(f'<polygon points="{poly}" fill="{c}"/>')
        path = ' '.join(f'{fmt(p)},{fmt(q)}' for p, q in pts)
        dashed = f' stroke-dasharray="{dash}"' if dash else ''
        self.out.append(f'<polyline points="{path}" stroke="{c}" stroke-width="{sw}" '
                        f'fill="none" stroke-linejoin="round"{dashed}/>')

    def rule(self, x, y, u, v, c=RULE, sw=1, dash=''):
        self.link([(x, y), (u, v)], c, sw, False, dash)

    def panel(self, y, letter, title, note=''):
        self.text(22, y, f'({letter})', 20, BLUE, True, 'start')
        self.text(56, y, title, 20, INK, True, 'start')
        self.text(self.w-22, y, note, 15, MUTED, False, 'end')
        self.rule(22, y+12, self.w-22, y+12)

    def node(self, key):
        n = self.nodes[key]
        self.drawn.add(key)
        x, y, w, h = (n[k] for k in ('x', 'y', 'width', 'height'))
        c, fs = n['stroke'], n['font_size']
        self.out.append(f'<g id="{key}">')
        self.rect(x-w/2, y-h/2, w, h, n['fill'], c, 1.6, 4)
        sub = n.get('sublabel')
        self.text(x, y+fs*.34-(10 if sub else 0), n['label'], fs, c, True)
        if sub:
            self.text(x, y+15, sub, 14, INK)
        self.out.append('</g>')
        return x, y

    def finish(self):
        assert self.drawn == set(self.nodes), set(self.nodes) - self.drawn
        return '\n'.join(self.out + ['</svg>', ''])


def soc(p):
    p.panel(31, 'a', 'Single-chip RTL', 'e814578  /  groq_lpu_chip_top  /  CDC enabled')
    for key in ('apb', 'csr', 'axis', 'dma', 'imem', 'arb', 'link',
                'kv', 'fwht', 'quant', 'dot', 'sample'):
        p.node(key)
    for y, c in [(106, VIOLET), (183, BLUE), (260, TEAL)]:
        p.link([(166, y), (194, y)], c)
    p.link([(360, 183), (396, 183)], BLUE)
    p.link([(377, 183), (377, 109), (396, 109)], BLUE)
    p.dot(377, 183, 3, BLUE)
    p.link([(360, 260), (396, 260)], TEAL)
    p.link([(470, 232), (470, 211)], TEAL)
    p.link([(277, 78), (277, 60), (678, 60), (678, 78)], VIOLET, 2, True, '6 4')
    p.link([(544, 94), (583, 94)], BLUE)
    p.link([(583, 119), (544, 119)], VIOLET, 2, True, '5 3')
    p.link([(544, 183), (583, 183)], TEAL)
    p.link([(773, 131), (822, 131)], BLUE)
    p.link([(822, 155), (773, 155)], BLUE)
    p.rect(583, 78, 190, 133, PAPER, INK, 2, 4)
    p.text(678, 102, 'N superlanes', 18, INK, True)
    for j in range(3):
        for i in range(8):
            c = p.nodes[f's{i}']['stroke']
            p.rect(599+20*i, 114+16*j, 17, 12, c if j == 2 else PALE[c], c, 1)
    p.text(678, 183, '8 × 144-bit bundle', 15)
    p.text(678, 201, 'shared by all N', 15)
    p.text(22, 318, 'Solid arrows show data transfers.', 15, MUTED, False, 'start')
    p.rule(327, 313, 361, 313, VIOLET, 2, '6 4')
    p.text(371, 318, 'Run · PC / row', 15, VIOLET, False, 'start')
    p.text(978, 318, 'Dot and sampler use dedicated top-level ports.', 15, AMBER, False, 'end')

    p.panel(359, 'b', 'Inside one superlane', 'Reads tap the stream  /  local injections can replace it')
    for i in range(8):
        x, _ = p.node(f's{i}')
        p.text(x, 397, f'{i}', 16, MUTED, True)
        p.rule(x, 469, x, 550, MUTED, 1.3)
        for y, c in [(501, BLUE), (550, TEAL)]:
            p.rect(x-6, y-8, 12, 16, PAPER, c, 2)
            if i < 7:
                ends = [(x+6, y), (x+114, y)]
                p.link(ends if y == 501 else ends[::-1], c, 3, tip=10)
    p.text(24, 590, '16 eastbound streams', 16, BLUE, True, 'start')
    p.text(500, 590, '128 bits per channel  ·  1 hop per clock', 16, INK, True)
    p.text(976, 590, '16 westbound streams', 16, TEAL, True, 'end')


def schedule(p):
    p.panel(31, 'a', '144-bit instruction format', '20 fields  /  18 bytes in a GBIN image')
    boundary = 144
    for (label, high, low, sub), c in zip(p.spec['fields'], [VIOLET, BLUE, AMBER, TEAL, INK]):
        assert high+1 == boundary
        x, w = 32+(143-high)*6.5, (high-low+1)*6.5
        p.text(x+w/2, 69, f'[{high}:{low}]', 15, c, True)
        p.rect(x, 80, w, 62, PALE[c], c, 1.5)
        p.text(x+w/2, 105, label, 17, c, True)
        p.text(x+w/2, 128, sub, 14)
        boundary = low
    assert boundary == 0
    p.panel(188, 'b', 'An operand in space and time', 'Illustrative schedule  /  weights loaded before cycle 0')
    p.text(25, 248, 'Slice', 16, MUTED, True, 'start')
    for i in range(8):
        x = 226 + 100*i
        p.text(x, 248, f't + {i}' if i else 't', 16, INK, True)
        p.rule(x, 262, x, 521, RULE, 1, '4 4')
    for i, lab in enumerate(['MEM W', 'SXM', 'VXM', 'MXM W']):
        y = 301 + 64*i
        p.rule(24, y-32, 976, y-32)
        p.text(26, y+6, i+1, 16, MUTED, True, 'start')
        p.text(54, y+6, lab, 17, INK, True, 'start')
        p.rule(176, y, 976, y, RULE, 1, '3 4')
    p.rule(24, 525, 976, 525)
    for i in range(7):
        a, b = p.nodes[f't{i}'], p.nodes[f't{i+1}']
        d = b['y'] - a['y']
        dx = min(38, 1800 / abs(d)) if d else 38
        c = BLUE if i < 4 else (AMBER if i < 6 else TEAL)
        p.link([(a['x']+dx, a['y']+d*dx/100),
                (b['x']-dx, b['y']-d*dx/100)], c, 2.5, tip=8)
    for i in range(8):
        p.node(f't{i}')
    # Clear the grid below the three annotations.
    p.rect(445, 286, 180, 27)
    p.rect(724, 349, 188, 28)
    p.rect(188, 478, 324, 31)
    p.text(535, 307, 'Eastbound operand', 16, BLUE, True)
    p.text(818, 370, 'Westbound result', 16, TEAL, True)
    p.text(196, 500, 'Two cycles from MAC issue to injection', 16, AMBER, True, 'start')
    p.text(25, 563, 'Arrival cycle', 17, INK, True, 'start')
    p.text(180, 563, '=  issue cycle  +  producer latency  +  slice distance', 17, INK, False, 'start')
    p.text(976, 563, '0 + 1 + 3 = 4   ·   4 + 2 + 1 = 7', 16, BLUE, True, 'end')


def mxm(p):
    p.panel(31, 'a', 'One INT8 matrix slice', '16 output columns  /  one column expanded at right')
    p.text(152, 76, 'Weight bank B0 or B1', 16, INK, True)
    p.text(152, 99, '16 × 16 signed bytes', 15, MUTED)
    for r in range(16):
        y = 125+12*r
        p.rect(22, y-5, 12, 10, PALE[BLUE], BLUE, 1)
        p.link([(34, y), (51, y)], BLUE, 1.4, tip=5)
        for col in range(16):
            p.rect(53+12*col, y-5, 10, 10, AMBER if col == 10 else PALE[TEAL],
                   AMBER if col == 10 else TEAL, .9)
    p.text(178, 115, 'c', 15, AMBER, True)
    p.rule(178, 312, 178, 322, AMBER, 2)
    p.text(137, 346, '16 activations', 16, BLUE, True)
    p.text(137, 367, 'shared across columns', 14, MUTED)
    p.rule(250, 119, 302, 83, MUTED, 1.3, '4 3')
    p.rule(250, 311, 302, 348, MUTED, 1.3, '4 3')
    p.text(343, 74, 'INT8 × INT8', 15, BLUE, True)
    p.text(458, 74, '16-bit reg.', 15, AMBER, True)
    p.text(655, 74, '20-bit adder tree', 16, INK, True)
    p.text(907, 74, 'Column c', 16, AMBER, True)
    rows = [96+16*i for i in range(16)]
    for y in rows:
        p.text(319, y+4, '×', 15, BLUE, True)
        p.link([(333, y), (413, y)], BLUE, 1.4, tip=6)
        p.rect(413, y-6, 80, 12, PALE[AMBER], AMBER, 1.2)
        p.rule(420, y-5, 420, y+5, AMBER)
    last = 493
    for level, x in enumerate([554, 627, 700, 773]):
        next_rows = []
        for y1, y2 in zip(rows[::2], rows[1::2]):
            y = (y1+y2)/2
            next_rows.append(y)
            for v in (y1, y2):
                p.link([(last, v), (x-27, v), (x-27, y), (x-8, y)], INK, 1.45, False)
            p.dot(x, y, 8, PAPER, INK, 1.45)
            p.text(x, y+4.5, '+', 14, INK, True)
        rows, last = next_rows, x+8
        p.text(x, 358, 8 >> level, 15, MUTED, True)
    p.link([(781, 216), (806, 216)], INK)
    p.dot(818, 216, 12, PALE[AMBER], AMBER, 2)
    p.text(818, 222, '+', 20, AMBER, True)
    p.link([(830, 216), (855, 216)], AMBER)
    p.node('acc')
    p.link([(907, 184), (907, 131), (818, 131), (818, 204)], AMBER)
    p.text(863, 118, 'Feedback', 15, AMBER, True)
    p.link([(907, 248), (907, 292)], TEAL)
    p.text(907, 313, 'Low byte', 16, TEAL, True)
    p.text(907, 333, 'to stream', 15, TEAL)
    p.text(412, 363, '16 products', 15, AMBER, True)
    p.panel(397, 'b', 'Back-to-back MACs', 'Initiation interval 1  /  latency 2 cycles')
    for i in range(5):
        x = 264+156*i
        p.text(x, 429, f't + {i}' if i else 't', 15, MUTED, True)
        p.rule(x, 436, x, 569, RULE, 1, '3 4')
    for i, op in enumerate('ABC'):
        y = 451+49*i
        p.text(25, y+6, f'Operation {op}', 16, INK, True, 'start')
        for j in range(3):
            x, _ = p.node(op+str(j))
            if j < 2:
                p.link([(x+65, y), (x+91, y)], MUTED)
    p.text(500, 594, 'Commit priority    /    clear   >   preload   >   valid MAC   >   hold', 16, INK, True)


def cluster(p):
    p.panel(31, 'a', 'Reduced layer fixture', 'Seed 9106  /  Stories260K subset + synthetic KV history')
    for key in ('input', 'lower', 'program', 'package', 'stimulus'):
        p.node(key)
    for x in (184, 416):
        p.link([(x, 123), (x+32 if x == 184 else x+34, 123)])
    for y in (89, 166):
        p.link([(650, 123), (678, 123), (678, y), (708, y)])
    p.dot(678, 123, 3)
    p.panel(231, 'b', 'Programmable eight-chip testbench', 'groq_programmable_cluster  /  separate RTL hierarchy')
    for i in range(8):
        x, y = p.node(f'chip{i}')
        p.rect(x-52, 265, 104, 38, PALE[TEAL], TEAL, 1.5, 3)
        p.text(x, 290, 'IMEM', 16, TEAL, True)
        p.link([(x, 303), (x, 328)], TEAL)
        p.rect(x-52, 406, 104, 34, PALE[VIOLET], VIOLET, 1.5, 3)
        p.text(x, 429, 'PCS', 16, VIOLET, True)
        for y1, y2 in ((382, 406), (440, 464)):
            p.link([(x-9, y1), (x-9, y2)], BLUE)
            p.link([(x+9, y2), (x+9, y1)], TEAL)
    p.rect(28, 464, 944, 52, WASH, INK, 1.6, 3)
    p.text(500, 496, '8 × 8 switch    /    direct mode selected in prog_cluster', 18, INK, True)
    p.text(500, 551, 'Eight groq_lpu_top cores    /    1,024 IMEM entries per slice    /    accumulator snapshots enabled', 16, MUTED)


def timing(p):
    p.panel(31, 'a', 'Historical setup path', 'e5565ee  /  pcfix04/route  /  1,200 ps core')
    prev = None
    for key in ('pc', 'bounds', 'mux', 'zero', 'apb'):
        n = p.nodes[key]
        x, y = p.node(key)
        if prev:
            p.link([(prev, y), (x-n['width']/2, y)])
        prev = x + n['width']/2
    p.text(22, 173, 'Launch', 15, VIOLET, True, 'start')
    p.text(978, 173, 'APB output    /    csr_prdata_o[27] in TT and [25] in SS', 15, BLUE, True, 'end')
    p.panel(219, 'b', 'Worst slack by search scope', 'Predictive ASAP7  /  estimated parasitics after global routing')
    p.text(22, 269, 'Scope', 16, MUTED, True, 'start')
    for i in range(5):
        x = 204 + i*133
        p.rule(x, 282, x, 499, RULE if i < 4 else INK, 1 if i < 4 else 2)
        p.text(x, 269, str(i-4) if i < 4 else '0 ns', 15, MUTED)
    for j, (name, c) in enumerate([('TT', BLUE), ('SS', AMBER)]):
        p.text(836+107*j, 269, name+' (ns)', 16, c, True)
    for i, (label, tt, ss) in enumerate(p.spec['slacks_ps']):
        y = 304 + i*43
        p.text(22, y+5, label, 16, INK, not i, 'start')
        a, b = 736+tt*.133, 736+ss*.133
        assert 204 <= b < a <= 736
        p.rule(b, y, a, y, MUTED, 2)
        p.dot(a, y, 6.5, BLUE)
        p.rect(b-6, y-6, 12, 12, AMBER)
        for j, (v, c) in enumerate([(tt, BLUE), (ss, AMBER)]):
            p.text(836+107*j, y+6, f'{v/1000:.3f}', 17, c, True)
    p.dot(30, 526, 6, BLUE)
    p.text(45, 531, 'TT  0.70 V / 25 °C', 15, BLUE, True, 'start')
    p.rect(220, 520, 12, 12, AMBER)
    p.text(241, 531, 'SS  0.63 V / 100 °C', 15, AMBER, True, 'start')
    p.text(978, 531, 'Scopes overlap. Negative slack violates the period.', 15, INK, False, 'end')


def check_timing(spec, source):
    entry = json.loads(source.read_text(encoding='utf-8'))[spec['measurement']]
    assert entry['selected'] == spec['run']
    trial, = (t for t in entry['trials'] if t['run'] == spec['run'])
    assert trial['period_ps']['core'] == 1200
    for j, corner in enumerate(('tt', 'ss')):
        values = [trial['paths'][corner]['max']['core']['slack_ps']]
        values.extend(trial['scoped'][corner][k]['slack_ps']
                      for k in ('icu', 'mbist', 'product', 'reduce'))
        assert [r[1+j] for r in spec['slacks_ps']] == values, corner


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='fail on stale SVGs')
    parser.add_argument('--measurements', type=Path, help='verify timing against ppa_measured.json')
    args = parser.parse_args()
    for plot in (soc, schedule, mxm, cluster, timing):
        name = plot.__name__
        spec = json.loads((HERE/'specs'/f'{name}.json').read_text(encoding='utf-8'))
        if plot == timing and args.measurements:
            check_timing(spec, args.measurements)
        plate = Plate(spec)
        plot(plate)
        svg = plate.finish().encode('utf-8')
        path = HERE/f'{name}.svg'
        if args.check:
            if path.read_bytes() != svg:
                raise SystemExit(f'Regenerate {path}')
        else:
            path.write_bytes(svg)
        print(f'{name}.svg  {len(svg)} bytes')


if __name__ == '__main__':
    main()
