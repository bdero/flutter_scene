/* Reads sanitized metadata for the paint comparison matrix.
 *
 *   clang -O2 -o ../../.delegate/paint_metadata tool/paint_metadata.c \
 *     -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib -lharfbuzz
 *   paint_metadata <font> [--face N]
 */
#include <hb.h>
#include <hb-ot.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main (int argc, char **argv)
{
  if (argc != 2 && (argc != 4 || strcmp (argv[2], "--face")))
  {
    fprintf (stderr, "usage: paint_metadata <font> [--face N]\n");
    return 2;
  }
  unsigned face_index = argc == 4 ? (unsigned) strtoul (argv[3], NULL, 10) : 0;
  hb_blob_t *blob = hb_blob_create_from_file_or_fail (argv[1]);
  if (!blob) return 1;
  hb_face_t *face = hb_face_create (blob, face_index);
  unsigned axis_count = hb_ot_var_get_axis_count (face);
  hb_ot_var_axis_info_t *axes = NULL;
  float *coordinates = NULL;
  if (axis_count)
  {
    axes = calloc (axis_count, sizeof *axes);
    coordinates = calloc (axis_count, sizeof *coordinates);
    if (!axes || !coordinates)
    {
      free (axes);
      free (coordinates);
      hb_face_destroy (face);
      hb_blob_destroy (blob);
      return 1;
    }
    hb_ot_var_get_axis_infos (face, 0, &axis_count, axes);
  }

  printf ("{\"glyphs\":%u,\"palettes\":%u,\"axes\":[",
          hb_face_get_glyph_count (face), hb_ot_color_palette_get_count (face));
  for (unsigned i = 0; i < axis_count; i++)
  {
    if (i) putchar (',');
    printf ("{\"tag\":\"%08x\",\"min\":%.9g,\"default\":%.9g,\"max\":%.9g}",
            axes[i].tag, (double) axes[i].min_value,
            (double) axes[i].default_value, (double) axes[i].max_value);
  }
  printf ("],\"instances\":[");
  unsigned instances = hb_ot_var_get_named_instance_count (face);
  for (unsigned i = 0; i < instances; i++)
  {
    unsigned length = axis_count;
    hb_ot_var_named_instance_get_design_coords (face, i, &length, coordinates);
    if (i) putchar (',');
    putchar ('[');
    for (unsigned j = 0; j < length; j++)
    {
      if (j) putchar (',');
      printf ("%.9g", (double) coordinates[j]);
    }
    putchar (']');
  }
  printf ("]}\n");
  free (axes);
  free (coordinates);
  hb_face_destroy (face);
  hb_blob_destroy (blob);
  return 0;
}
