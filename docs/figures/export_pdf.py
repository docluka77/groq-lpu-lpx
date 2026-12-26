#!/usr/bin/env python3
"""Export the five trusted local plates using librsvg and Cairo on Linux."""
import ctypes as c
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
PTR, STR, NUM = c.c_void_p, c.c_char_p, c.c_double


def bind(lib, name, result, *types):
    func = getattr(lib, name)
    func.restype, func.argtypes = result, types
    return func


def main():
    svg = c.CDLL('librsvg-2.so.2')
    cairo = c.CDLL('libcairo.so.2')
    gobject = c.CDLL('libgobject-2.0.so.0')
    read = bind(svg, 'rsvg_handle_new_from_file', PTR, STR, PTR)
    paint = bind(svg, 'rsvg_handle_render_cairo', c.c_int, PTR, PTR)
    release = bind(gobject, 'g_object_unref', None, PTR)
    create = bind(cairo, 'cairo_pdf_surface_create', PTR, STR, NUM, NUM)
    metadata = bind(cairo, 'cairo_pdf_surface_set_metadata', None, PTR, c.c_int, STR)
    output = HERE/'architecture.pdf'
    surface = create(bytes(output), 750, 476)
    metadata(surface, 0, b'Tensor streaming RTL | Architecture and measured timing')
    metadata(surface, 1, b'groq-lpu-lpx')
    # Stable metadata dates this edition to the measured engineering revision.
    metadata(surface, 5, b'2026-12-23T23:00:13+08:00')
    ctx = bind(cairo, 'cairo_create', PTR, PTR)(surface)
    try:
        for name in ('soc', 'schedule', 'mxm', 'cluster', 'timing'):
            spec = json.loads((HERE/'specs'/f'{name}.json').read_text(encoding='utf-8'))
            height = spec['canvas']['height']
            handle = read(bytes(HERE/f'{name}.svg'), None)
            if not handle:
                raise ValueError(f'Failed to open {name}.svg')
            try:
                bind(cairo, 'cairo_save', None, PTR)(ctx)
                bind(cairo, 'cairo_translate', None, PTR, NUM, NUM)(ctx, 0, (476-.75*height)/2)
                bind(cairo, 'cairo_scale', None, PTR, NUM, NUM)(ctx, .75, .75)
                if not paint(handle, ctx):
                    raise ValueError(f'Failed to render {name}.svg')
                bind(cairo, 'cairo_restore', None, PTR)(ctx)
                bind(cairo, 'cairo_show_page', None, PTR)(ctx)
            finally:
                release(handle)
        bind(cairo, 'cairo_surface_finish', None, PTR)(surface)
        if bind(cairo, 'cairo_surface_status', c.c_int, PTR)(surface):
            raise OSError(f'Failed to write {output}')
    finally:
        bind(cairo, 'cairo_destroy', None, PTR)(ctx)
        bind(cairo, 'cairo_surface_destroy', None, PTR)(surface)


if __name__ == '__main__':
    main()
