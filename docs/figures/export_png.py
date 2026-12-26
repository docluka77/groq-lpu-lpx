#!/usr/bin/env python3
"""Render the repository's trusted SVG plates at 2x for GitHub README images."""
import argparse
import ctypes as c
import json
import struct

from export_pdf import HERE, PTR, STR, NUM, bind


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='compare bytes with the local rendering')
    args = parser.parse_args()
    svg = c.CDLL('librsvg-2.so.2')
    cairo = c.CDLL('libcairo.so.2')
    unref = bind(c.CDLL('libgobject-2.0.so.0'), 'g_object_unref', None, PTR)
    read = bind(svg, 'rsvg_handle_new_from_file', PTR, STR, PTR)
    paint = bind(svg, 'rsvg_handle_render_cairo', c.c_int, PTR, PTR)
    create = bind(cairo, 'cairo_image_surface_create', PTR, c.c_int, c.c_int, c.c_int)
    encode = bind(cairo, 'cairo_surface_write_to_png', c.c_int, PTR, STR)
    for name in ('soc', 'schedule', 'mxm', 'cluster', 'timing'):
        spec = json.loads((HERE/'specs'/f'{name}.json').read_text(encoding='utf-8'))
        width, height = [2*spec['canvas'][dim] for dim in ('width', 'height')]
        output = HERE/f'{name}.png'
        temp = HERE/f'.{name}.tmp.png'
        handle = read(bytes(HERE/f'{name}.svg'), None)
        if not handle:
            raise ValueError(f'Invalid SVG for {name}')
        surface = create(0, width, height)
        ctx = bind(cairo, 'cairo_create', PTR, PTR)(surface)
        try:
            bind(cairo, 'cairo_scale', None, PTR, NUM, NUM)(ctx, 2, 2)
            if not paint(handle, ctx) or encode(surface, bytes(temp)):
                raise OSError(f'Failed to render {name}')
            data = temp.read_bytes()
            if data[:8] != b'\x89PNG\r\n\x1a\n' or struct.unpack('>II', data[16:24]) != (width, height):
                raise ValueError(f'Unexpected PNG header for {name}')
            if args.check:
                if data != output.read_bytes():
                    raise SystemExit(f'Regenerate {name}.png using the same fonts and libraries')
            else:
                temp.replace(output)
            print(f'{name}.png  {width} x {height}  {len(data)} bytes')
        finally:
            if temp.exists():
                temp.unlink()
            bind(cairo, 'cairo_destroy', None, PTR)(ctx)
            bind(cairo, 'cairo_surface_destroy', None, PTR)(surface)
            unref(handle)


if __name__ == '__main__':
    main()
