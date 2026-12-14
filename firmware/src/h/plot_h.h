/* The NanoVNA-H's sweep screen (image 5), as the F V2's open firmware draws its own
 * (src/common/plot.c): two plots of any of VMAT VNA's seventeen chart quantities, four markers, a
 * Smith chart. */
#ifndef PLOT_H_H
#define PLOT_H_H

#include <stdbool.h>
#include <stdint.h>

/* The formats, in the F V2's order (so its shell names and settings mean the same here). */
enum plot_h_format {
    PH_S11DB, PH_SWR, PH_S11PHASE, PH_R, PH_X, PH_S21DB, PH_S21PHASE,
    PH_DELAY, PH_Z, PH_ZPHASE, PH_Q, PH_L, PH_C, PH_G, PH_B, PH_MISMATCH, PH_POWER, PH_FORMATS,
};
extern const char *const plot_h_format_names[PH_FORMATS];   /* for the shell: "s11db" ... */
extern const char *const plot_h_format_labels[PH_FORMATS];  /* for the menu: "|S11| dB" ... */
#define PH_GROUPS 4
extern const char *const plot_h_group_names[PH_GROUPS];
extern const uint8_t plot_h_groups[PH_GROUPS][8];             /* each ended by PH_FORMATS */
enum plot_h_format plot_h_format(int slot);                   /* 0 the upper plot, 1 the lower */
void plot_h_set_format(int slot, enum plot_h_format f);

/* Four markers, as the F V2's: each stays at a frequency or follows the lowest SWR, the highest
 * or the lowest |S21|; the active one is described by the readout. */
#define PH_MARKERS 4
enum plot_h_mark { PH_MARK_FIXED, PH_MARK_SWR, PH_MARK_PEAK, PH_MARK_DIP };
void plot_h_marker(int n, bool *on, enum plot_h_mark *mode, uint32_t *hz, int *index);
int plot_h_marker_active(void);
void plot_h_marker_set(int n, bool on, enum plot_h_mark mode, uint32_t hz);
void plot_h_marker_select(int n);
/* The active marker a point to the left (-1) or right (+1); it stays there after. */
void plot_h_marker_step(int by);
/* A tap at (x, y) in the view shown (0 the sweep, 1 the Smith chart): on a plot or the chart, the
 * active marker goes to the point there (true); anywhere else, false. */
bool plot_h_place_marker(int view, int x, int y);
/* What marker n reads: its frequency and the reflection there; false when off or outside. */
bool plot_h_marker_value(int n, double *f, double g[2]);

/* The whole screen drawn for the sweep commands_h_shown gives (nothing before the first). */
void plot_h_draw(void);
/* The same sweep on a Smith chart, the active marker read out beside it. */
void plot_h_draw_smith(void);

#endif
