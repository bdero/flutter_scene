/* Prints HarfBuzz's paint stream for every glyph of a font, the reference
 * that tool/dump_paint.dart is compared against.
 *
 *   clang -O2 -o paint_oracle tool/paint_oracle.c \
 *     -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib -lharfbuzz
 *   ./paint_oracle <font> [--face N] [--palette N] [--ppem N]
 *                  [--variations tag=value,...] [--foreground RRGGBBAA]
 *
 * Floats print with six decimals (negative zero as zero), colors as RGBA
 * bytes with a foreground flag, and images as their format, size, extents
 * and the FNV-1a hash of their bytes.
 */
#include <hb.h>
#include <hb-ot.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { int level; } trace_t;

static double clean (float v) { return v == 0.f ? 0.0 : (double) v; }

static void indent (trace_t *t) { printf ("%*s", 2 * t->level, ""); }

static void print_color (hb_bool_t foreground, hb_color_t c)
{
  printf ("%s%d %d %d %d", foreground ? "fg " : "",
          hb_color_get_red (c), hb_color_get_green (c),
          hb_color_get_blue (c), hb_color_get_alpha (c));
}

static void push_transform (hb_paint_funcs_t *f, void *d, float xx, float yx,
                            float xy, float yy, float dx, float dy, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("transform %.6f %.6f %.6f %.6f %.6f %.6f\n", clean (xx), clean (yx),
          clean (xy), clean (yy), clean (dx), clean (dy));
  t->level++;
}

static void pop_transform (hb_paint_funcs_t *f, void *d, void *u)
{
  trace_t *t = d;
  t->level--;
  indent (t);
  printf ("end transform\n");
}

static void push_clip_glyph (hb_paint_funcs_t *f, void *d, hb_codepoint_t g,
                             hb_font_t *font, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("clip glyph %u\n", g);
  t->level++;
}

static void push_clip_rectangle (hb_paint_funcs_t *f, void *d, float x0,
                                 float y0, float x1, float y1, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("clip rectangle %.6f %.6f %.6f %.6f\n", clean (x0), clean (y0),
          clean (x1), clean (y1));
  t->level++;
}

static void pop_clip (hb_paint_funcs_t *f, void *d, void *u)
{
  trace_t *t = d;
  t->level--;
  indent (t);
  printf ("end clip\n");
}

static void color (hb_paint_funcs_t *f, void *d, hb_bool_t fg, hb_color_t c,
                   void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("solid ");
  print_color (fg, c);
  printf ("\n");
}

static hb_bool_t image (hb_paint_funcs_t *f, void *d, hb_blob_t *blob,
                        unsigned w, unsigned h, hb_tag_t format, float slant,
                        hb_glyph_extents_t *e, void *u)
{
  trace_t *t = d;
  unsigned length;
  const unsigned char *bytes =
      (const unsigned char *) hb_blob_get_data (blob, &length);
  unsigned hash = 2166136261u;
  for (unsigned i = 0; i < length; i++)
    hash = (hash ^ bytes[i]) * 16777619u;
  char tag[5] = {0};
  hb_tag_to_string (format, tag);
  indent (t);
  printf ("image %s size %u %u slant %.6f", tag, w, h, clean (slant));
  if (e)
    printf (" extents %d %d %d %d", e->x_bearing, e->y_bearing, e->width,
            e->height);
  printf (" bytes %u hash %08x\n", length, hash);
  return 1;
}

static void stops (trace_t *t, hb_color_line_t *line)
{
  unsigned n = hb_color_line_get_color_stops (line, 0, NULL, NULL);
  hb_color_stop_t *s = malloc (n * sizeof *s);
  hb_color_line_get_color_stops (line, 0, &n, s);
  indent (t);
  printf ("extend %d\n", hb_color_line_get_extend (line));
  for (unsigned i = 0; i < n; i++)
  {
    indent (t);
    printf ("stop %.6f ", clean (s[i].offset));
    print_color (s[i].is_foreground, s[i].color);
    printf ("\n");
  }
  free (s);
}

static void linear (hb_paint_funcs_t *f, void *d, hb_color_line_t *line,
                    float x0, float y0, float x1, float y1, float x2, float y2,
                    void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("linear %.6f %.6f %.6f %.6f %.6f %.6f\n", clean (x0), clean (y0),
          clean (x1), clean (y1), clean (x2), clean (y2));
  t->level++;
  stops (t, line);
  t->level--;
}

static void radial (hb_paint_funcs_t *f, void *d, hb_color_line_t *line,
                    float x0, float y0, float r0, float x1, float y1,
                    float r1, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("radial %.6f %.6f %.6f %.6f %.6f %.6f\n", clean (x0), clean (y0),
          clean (r0), clean (x1), clean (y1), clean (r1));
  t->level++;
  stops (t, line);
  t->level--;
}

static void sweep (hb_paint_funcs_t *f, void *d, hb_color_line_t *line,
                   float cx, float cy, float a0, float a1, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("sweep %.6f %.6f %.6f %.6f\n", clean (cx), clean (cy), clean (a0),
          clean (a1));
  t->level++;
  stops (t, line);
  t->level--;
}

static void push_group (hb_paint_funcs_t *f, void *d, void *u)
{
  trace_t *t = d;
  indent (t);
  printf ("group\n");
  t->level++;
}

static void pop_group (hb_paint_funcs_t *f, void *d,
                       hb_paint_composite_mode_t mode, void *u)
{
  trace_t *t = d;
  t->level--;
  indent (t);
  printf ("end group %d\n", mode);
}

int main (int argc, char **argv)
{
  if (argc < 2)
  {
    fprintf (stderr, "usage: paint_oracle <font> [options]\n");
    return 2;
  }
  unsigned face_index = 0, palette = 0, ppem = 0;
  const char *variations = NULL;
  hb_color_t foreground = HB_COLOR (0x30, 0x20, 0x10, 0xff);
  for (int i = 2; i + 1 < argc; i += 2)
  {
    if (!strcmp (argv[i], "--face")) face_index = atoi (argv[i + 1]);
    else if (!strcmp (argv[i], "--palette")) palette = atoi (argv[i + 1]);
    else if (!strcmp (argv[i], "--ppem")) ppem = atoi (argv[i + 1]);
    else if (!strcmp (argv[i], "--variations")) variations = argv[i + 1];
    else if (!strcmp (argv[i], "--foreground"))
    {
      unsigned v = (unsigned) strtoul (argv[i + 1], NULL, 16);
      foreground = HB_COLOR (v >> 8 & 0xff, v >> 16 & 0xff, v >> 24 & 0xff,
                             v & 0xff);
    }
  }
  hb_blob_t *blob = hb_blob_create_from_file_or_fail (argv[1]);
  if (!blob) return 1;
  hb_face_t *face = hb_face_create (blob, face_index);
  hb_font_t *font = hb_font_create (face);
  unsigned upem = hb_face_get_upem (face);
  hb_font_set_scale (font, upem, upem);
  if (ppem) hb_font_set_ppem (font, ppem, ppem);
  if (variations)
  {
    hb_variation_t vars[32];
    unsigned count = 0;
    char *copy = strdup (variations), *save = NULL;
    for (char *item = strtok_r (copy, ",", &save); item && count < 32;
         item = strtok_r (NULL, ",", &save))
      if (hb_variation_from_string (item, -1, &vars[count])) count++;
    hb_font_set_variations (font, vars, count);
    free (copy);
  }

  hb_paint_funcs_t *funcs = hb_paint_funcs_create ();
  hb_paint_funcs_set_push_transform_func (funcs, push_transform, NULL, NULL);
  hb_paint_funcs_set_pop_transform_func (funcs, pop_transform, NULL, NULL);
  hb_paint_funcs_set_push_clip_glyph_func (funcs, push_clip_glyph, NULL, NULL);
  hb_paint_funcs_set_push_clip_rectangle_func (funcs, push_clip_rectangle,
                                               NULL, NULL);
  hb_paint_funcs_set_pop_clip_func (funcs, pop_clip, NULL, NULL);
  hb_paint_funcs_set_color_func (funcs, color, NULL, NULL);
  hb_paint_funcs_set_image_func (funcs, image, NULL, NULL);
  hb_paint_funcs_set_linear_gradient_func (funcs, linear, NULL, NULL);
  hb_paint_funcs_set_radial_gradient_func (funcs, radial, NULL, NULL);
  hb_paint_funcs_set_sweep_gradient_func (funcs, sweep, NULL, NULL);
  hb_paint_funcs_set_push_group_func (funcs, push_group, NULL, NULL);
  hb_paint_funcs_set_pop_group_func (funcs, pop_group, NULL, NULL);
  hb_paint_funcs_make_immutable (funcs);

  unsigned glyphs = hb_face_get_glyph_count (face);
  for (unsigned g = 0; g < glyphs; g++)
  {
    trace_t t = {1};
    printf ("glyph %u\n", g);
    hb_font_paint_glyph (font, g, funcs, &t, palette, foreground);
  }
  return 0;
}
