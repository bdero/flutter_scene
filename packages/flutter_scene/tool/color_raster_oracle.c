/* Renders color glyphs with HarfBuzz's rasterizer, the reference that
 * tool/check_color_glyphs.dart compares the color glyph shader's CPU mirror
 * against.
 *
 *   clang -O2 -o color_raster_oracle tool/color_raster_oracle.c \
 *     -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib \
 *     -lharfbuzz -lharfbuzz-raster
 *   ./color_raster_oracle <font> <ppem> [--palette N]
 *                         [--foreground RRGGBBAA] [--glyphs a,b,c]
 *
 * Every glyph renders into one box: the font's head bounding box scaled to
 * ppem pixels per em and rounded out, font units y up mapped to pixels by
 * x * s - left, y * s - bottom. Prints "box <left> <bottom> <width>
 * <height>" once, then per glyph "glyph <id>" and width * height
 * premultiplied RGBA bytes, bottom row first.
 */
#include <hb.h>
#include <hb-ot.h>
#include <hb-raster.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main (int argc, char **argv)
{
  if (argc < 3)
  {
    fprintf (stderr, "usage: color_raster_oracle <font> <ppem> [options]\n");
    return 2;
  }
  float ppem = atof (argv[2]);
  unsigned palette = 0;
  hb_color_t foreground = HB_COLOR (0x10, 0x20, 0x30, 0xff);
  const char *glyph_list = NULL;
  for (int i = 3; i + 1 < argc; i += 2)
  {
    if (!strcmp (argv[i], "--palette")) palette = atoi (argv[i + 1]);
    else if (!strcmp (argv[i], "--glyphs")) glyph_list = argv[i + 1];
    else if (!strcmp (argv[i], "--foreground"))
    {
      unsigned v = (unsigned) strtoul (argv[i + 1], NULL, 16);
      foreground = HB_COLOR (v >> 8 & 0xff, v >> 16 & 0xff, v >> 24 & 0xff,
                             v & 0xff);
    }
  }
  hb_blob_t *blob = hb_blob_create_from_file_or_fail (argv[1]);
  if (!blob) return 1;
  hb_face_t *face = hb_face_create (blob, 0);
  hb_font_t *font = hb_font_create (face);
  unsigned upem = hb_face_get_upem (face);
  hb_font_set_scale (font, upem, upem);

  /* The head table's bounding box: xMin, yMin, xMax, yMax at offset 36. */
  hb_blob_t *head = hb_face_reference_table (face, HB_TAG ('h','e','a','d'));
  unsigned length;
  const unsigned char *h = (const unsigned char *) hb_blob_get_data (head, &length);
  short bbox[4] = {0, 0, (short) upem, (short) upem};
  if (length >= 44)
    for (int k = 0; k < 4; k++)
      bbox[k] = (short) (h[36 + 2 * k] << 8 | h[37 + 2 * k]);
  float s = ppem / upem;
  int left = (int) floorf (bbox[0] * s) - 1;
  int bottom = (int) floorf (bbox[1] * s) - 1;
  int right = (int) ceilf (bbox[2] * s) + 1;
  int top = (int) ceilf (bbox[3] * s) + 1;
  unsigned width = right - left, height = top - bottom;
  printf ("box %d %d %u %u\n", left, bottom, width, height);

  hb_raster_paint_t *paint = hb_raster_paint_create_or_fail ();
  hb_raster_paint_set_palette (paint, palette);
  hb_raster_paint_set_foreground (paint, foreground);
  unsigned glyphs = hb_face_get_glyph_count (face);
  char *list = glyph_list ? strdup (glyph_list) : NULL;
  char *save = NULL;
  char *item = list ? strtok_r (list, ",", &save) : NULL;
  for (unsigned g = 0;; g++)
  {
    unsigned glyph = g;
    if (list)
    {
      if (!item) break;
      glyph = (unsigned) atoi (item);
      item = strtok_r (NULL, ",", &save);
    }
    else if (g >= glyphs)
      break;
    hb_raster_paint_reset (paint);
    hb_raster_paint_set_palette (paint, palette);
    hb_raster_paint_set_foreground (paint, foreground);
    hb_raster_paint_set_transform (paint, s, 0, 0, s, -left, -bottom);
    hb_raster_extents_t extents = {0, 0, width, height, width * 4};
    hb_raster_paint_set_extents (paint, &extents);
    hb_raster_paint_glyph (paint, font, glyph);
    hb_raster_image_t *image = hb_raster_paint_render (paint);
    printf ("glyph %u\n", glyph);
    unsigned char *rgba = calloc (width * height, 4);
    if (image)
    {
      hb_raster_extents_t e;
      hb_raster_image_get_extents (image, &e);
      const uint8_t *buf = hb_raster_image_get_buffer (image);
      /* BGRA32 premultiplied, placed at e.x_origin, e.y_origin. */
      for (unsigned y = 0; buf && y < e.height; y++)
        for (unsigned x = 0; x < e.width; x++)
        {
          int px = e.x_origin + (int) x, py = e.y_origin + (int) y;
          if (px < 0 || py < 0 || px >= (int) width || py >= (int) height)
            continue;
          const uint8_t *src = buf + (size_t) y * e.stride + x * 4;
          unsigned char *dst = rgba + ((size_t) py * width + px) * 4;
          dst[0] = src[2];
          dst[1] = src[1];
          dst[2] = src[0];
          dst[3] = src[3];
        }
      hb_raster_paint_recycle_image (paint, image);
    }
    fwrite (rgba, 4, width * height, stdout);
    printf ("\n");
    free (rgba);
  }
  free (list);
  return 0;
}
