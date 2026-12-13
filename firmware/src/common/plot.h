/* The sweep screen (image 5): the last sweep as |S11| in dB and SWR, or on a Smith chart, with its
 * range, whether the readings are corrected, and the point of lowest SWR. It draws through
 * engine_screen_fill and engine_screen_blit only, so the host tests draw the same screen into
 * memory. */
#ifndef PLOT_H
#define PLOT_H

#include <stdbool.h>
#include <stdint.h>

#include "engine.h"

/* The sweep view's layout, in pixels. */
#define PLOT_LEFT 64
#define PLOT_WIDTH 721  /* ten divisions of 72 pixels, both edges included */
#define PLOT_S11_TOP 48
#define PLOT_S11_HEIGHT 169  /* 0 to -40 dB, 5 dB a division of 21 pixels */
#define PLOT_SWR_TOP 242
#define PLOT_SWR_HEIGHT 161  /* SWR 1 to 5, 0.5 a division of 20 pixels */
/* The Smith chart's centre and radius. */
#define PLOT_SMITH_X 232
#define PLOT_SMITH_Y 244
#define PLOT_SMITH_R 208
#define PLOT_FOOTER_TOP 460  /* the status line below the sweep screen, drawn by the firmware */

#define PLOT_RGB(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))
#define PLOT_BG PLOT_RGB(0, 0, 0)
#define PLOT_GRID PLOT_RGB(60, 60, 60)
#define PLOT_EDGE PLOT_RGB(130, 130, 130)    /* the Smith chart's outer circle */
#define PLOT_S11_COLOR PLOT_RGB(255, 214, 10)
#define PLOT_SWR_COLOR PLOT_RGB(64, 200, 255)
#define PLOT_MARKER PLOT_RGB(240, 240, 240)

/* The most points the screen keeps of a sweep taken in parts (as VMAT VNA takes one of more
 * than 201 points): the app's largest sweep. */
#define PLOT_MAX_POINTS 1601

enum plot_view { PLOT_VIEW_SWEEP, PLOT_VIEW_SMITH, PLOT_VIEWS };
extern const char *const plot_view_names[PLOT_VIEWS];

/* What each of the sweep view's two plots shows: the quantities VMAT VNA's charts have. |S11|
 * dB, SWR, the phases and the power delivered have fixed scales; the others scale themselves to
 * the sweep. The ten from 0.5.10 come after the first seven, so kept settings keep their meaning.
 * L and C are the series part the reactance is (where it is of that sign; 0 elsewhere), G and B
 * the admittance in mS, the group delay from S21's phase over two points each side. */
enum plot_format {
    PLOT_FORMAT_S11DB, PLOT_FORMAT_SWR, PLOT_FORMAT_S11PHASE, PLOT_FORMAT_R, PLOT_FORMAT_X,
    PLOT_FORMAT_S21DB, PLOT_FORMAT_S21PHASE,
    PLOT_FORMAT_GROUP_DELAY, PLOT_FORMAT_Z, PLOT_FORMAT_ZPHASE, PLOT_FORMAT_Q, PLOT_FORMAT_L, PLOT_FORMAT_C,
    PLOT_FORMAT_G, PLOT_FORMAT_B, PLOT_FORMAT_MISMATCH, PLOT_FORMAT_POWER, PLOT_FORMATS,
};
extern const char *const plot_format_names[PLOT_FORMATS];   /* for the shell: "s11db" ... */
extern const char *const plot_format_labels[PLOT_FORMATS];  /* for the menu: "|S11| dB" ... */
/* The menu's four groups of formats, as VMAT VNA's chart menus have them: Reflection,
 * Impedance, Admittance, Transmission; each list ended by PLOT_FORMATS. */
#define PLOT_FORMAT_GROUPS 4
extern const char *const plot_format_group_names[PLOT_FORMAT_GROUPS];
extern const uint8_t plot_format_groups[PLOT_FORMAT_GROUPS][8];
enum plot_format plot_format(int slot);                     /* slot 0 the upper plot, 1 the lower */
void plot_set_format(int slot, enum plot_format f);
/* Whether a format is worked out from S21. */
bool plot_format_uses_s21(enum plot_format f);
/* Whether a plot shows S21 (then the analyser's own sweep measures it too). */
bool plot_needs_s21(void);

/* The Smith chart's layers, as VMAT VNA's: the inductive and capacitive halves tinted, the
 * circles of constant resistance and the arcs of constant reactance, the admittance grid's
 * conductance circles and susceptance arcs, SWR circles (1.5, 2, 3), return-loss circles (6, 10,
 * 15, 20 dB) and arcs of constant Q (0.5, 1, 2, 5). One bit each. */
enum plot_layer {
    PLOT_LAYER_HALVES, PLOT_LAYER_R, PLOT_LAYER_X, PLOT_LAYER_G, PLOT_LAYER_B, PLOT_LAYER_SWR, PLOT_LAYER_RL, PLOT_LAYER_Q,
    PLOT_LAYERS,
};
#define PLOT_LAYERS_DEFAULT ((1u << PLOT_LAYER_R) | (1u << PLOT_LAYER_X) | (1u << PLOT_LAYER_SWR))
extern const char *const plot_layer_names[PLOT_LAYERS];  /* for the shell: "halves", "r", ... */
uint8_t plot_smith_layers(void);
void plot_set_smith_layers(uint8_t layers);

/* The sweep on the screen, for a file: how many points, whether raw (uncorrected), and whether
 * every point has S21; then point i as measured (frequency, S11, and S21 or zeros), the electrical
 * delay taken out. S11 is kept to 1/8192, S21 to 0.01 dB and 0.01 degree. */
uint16_t plot_file_points(bool *raw, bool *with_s21);
void plot_file_point(uint16_t i, uint32_t *hz, struct cplx *s11, struct cplx *s21);

/* The screen's running average over the last 1 to 16 sweeps of the same range (only the screen). */
uint8_t plot_avg_sweeps(void);
void plot_set_avg_sweeps(uint8_t n);

/* The electrical delay the screen takes out of S11 and S21, in picoseconds (only the screen). */
int32_t plot_edelay(void);
void plot_set_edelay(int32_t ps);

/* Four markers. Each stays at a frequency or follows the lowest SWR, the highest or the lowest
 * |S21|; one is active (a tap places it, the readout describes it). */
#define PLOT_MARKERS 4
enum plot_marker_mode { PLOT_MARK_FIXED, PLOT_MARK_LOWEST_SWR, PLOT_MARK_PEAK_S21, PLOT_MARK_DIP_S21 };
/* Marker n: on, how it moves, its frequency, and its point on the sweep shown (-1: none). */
void plot_marker(int n, bool *on, enum plot_marker_mode *mode, uint32_t *hz, int *index);
int plot_marker_active(void);
/* What marker n reads: its frequency and the reflection there, between points where it falls
 * between (as the screen shows it, electrical delay included); false when off or outside. */
bool plot_marker_value(int n, double *f, struct cplx *g);
/* Sets marker n; when the active one is switched off, the first still on becomes active. */
void plot_marker_set(int n, bool on, enum plot_marker_mode mode, uint32_t hz);
/* Makes marker n active, and on (in the middle of the sweep) if it was off. */
void plot_marker_select(int n);
/* The active marker a point to the left (-1) or right (+1); it stays there after. */
void plot_marker_step(int by);
/* A tap at x, y: on a plot or the Smith chart, the active marker goes to the point there (true);
 * anywhere else, false. */
bool plot_place_marker(int x, int y);

/* Draws the last scan: data array 0 over sweep_now. A scan that starts one step after the last
 * one ended, with the same step, is the next part of the same sweep, and the screen shows the
 * parts together. raw: the readings are uncorrected. */
void plot_sweep(bool raw);
/* The view, and changing it: the sweep is drawn again in the new one when there is one. */
enum plot_view plot_view(void);
void plot_set_view(enum plot_view v);
/* Drawing happens a step at a time: plot_poll draws for up to 10 ms (from the main loop, between
 * commands), plot_flush draws whatever is left (before a screenshot). */
void plot_poll(void);
/* The last whole drawing's time in each stage, microseconds: the rows or places, the fixed parts,
 * the header, the first and second plot's columns, the text (`drawtime`). */
void plot_draw_times(uint32_t us[6]);
void plot_flush(void);
/* While held (a menu or the touch calibration has the screen), sweeps are kept but not drawn; let
 * go, the screen is drawn again whole, or with plot_release_panel only from x rightwards cleared
 * (where a menu's panel was) and the rest drawn over without a flash. */
void plot_hold(bool on);
void plot_release_panel(uint16_t x);
/* The impedance a reflection G means, on 50 ohm: R and X. */
void plot_impedance(struct cplx g, double *r, double *x);
/* Whether the sweep screen is up, and how long its last drawing took. */
bool plot_shown(void);
/* True while a drawing of the screen is under way. */
bool plot_drawing(void);
uint32_t plot_draw_ms(void);
/* Text in the 8 x 8 font, `scale` times larger (1 to 3), on a background; returns the x after it. */
uint16_t plot_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale);

#endif
