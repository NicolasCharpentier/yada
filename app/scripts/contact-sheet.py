#!/usr/bin/env python3
"""Assembles captures into a contact sheet: contact-sheet.py output.png image.png... (columns: COLS=3)."""
import os, subprocess, sys, tempfile
output, *images = sys.argv[1:]
js = """
ObjC.import('AppKit');
function run(a) {
  const output = a[0], cols = +a[1], w = +a[2], im = a.slice(3);
  const first = $.NSImage.alloc.initWithContentsOfFile(im[0]).size, h = Math.round(w * first.height / first.width), g = 8;
  const rows = Math.ceil(im.length / cols), W = cols * (w + g) + g, H = rows * (h + g) + g;
  const rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(null, W, H, 8, 4, true, false, $.NSDeviceRGBColorSpace, 0, 0);
  $.NSGraphicsContext.setCurrentContext($.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep));
  $.NSColor.grayColor.set; $.NSRectFill($.NSMakeRect(0, 0, W, H));
  im.forEach((p, i) => {
    const x = g + (i % cols) * (w + g), y = H - (Math.floor(i / cols) + 1) * (h + g);
    $.NSImage.alloc.initWithContentsOfFile(p).drawInRectFromRectOperationFraction($.NSMakeRect(x, y, w, h), $.NSZeroRect, $.NSCompositingOperationSourceOver, 1);
  });
  rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $()).writeToFileAtomically(output, true);
}"""
with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as f:
    f.write(js)
absolute = [os.path.abspath(p) for p in images]
subprocess.run(["osascript", "-l", "JavaScript", f.name, os.path.abspath(output), os.environ.get("COLS", "3"), os.environ.get("WIDTH", "620"), *absolute], check=True)
