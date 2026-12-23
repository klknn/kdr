module kdr.screenshot;

version (KdrDumpPreview):

import dplug.graphics : ImageRef, RGBA;

enum string SCREENSHOT_DIR = "screenshots";

/// Write a Dplug RGBA framebuffer to `screenshots/<filename>` in binary P6 PPM format.
void dumpPreviewPpm(ImageRef!RGBA fb, string filename) {
  import std.file : mkdirRecurse;
  import std.path : buildPath;
  import core.stdc.stdio : fopen, fprintf, fwrite, fclose;

  mkdirRecurse(SCREENSHOT_DIR);
  string path = buildPath(SCREENSHOT_DIR, filename) ~ '\0';
  if (auto f = fopen(path.ptr, "wb")) {
    fprintf(f, "P6\n%d %d\n255\n", fb.w, fb.h);
    foreach (y; 0 .. fb.h) {
      auto row = fb.scanline(y);
      foreach (x; 0 .. fb.w) {
        ubyte[3] rgb = [row[x].r, row[x].g, row[x].b];
        fwrite(rgb.ptr, 1, 3, f);
      }
    }
    fclose(f);
  }
}
