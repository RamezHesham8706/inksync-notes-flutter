"""Independent check of InkSync exports using MuPDF (pip install pymupdf).
Usage: cd packages/ink_core && dart run bin/export_demo.dart /tmp/out && python3 ../../tools/verify_export.py /tmp/out"""
import sys, fitz
d = sys.argv[1] if len(sys.argv) > 1 else "/tmp/out"
pdf = fitz.open(f"{d}/demo.pdf")
assert len(pdf) == 3, "expected 3 pages"
for i, p in enumerate(pdf):
    p.get_pixmap(dpi=100).save(f"{d}/pdf_p{i+1}.png")
for name in ("grid.svg", "pdfpage.svg"):
    fitz.open(f"{d}/{name}")[0].get_pixmap(dpi=60).save(f"{d}/{name}.png")
print("PDF + SVG open and render; PNGs written to", d)
