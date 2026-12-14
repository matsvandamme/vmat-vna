/* The NanoVNA-H's sweep screen (image 5): the sweep shown as |S11| dB and SWR. */
#ifndef PLOT_H_H
#define PLOT_H_H

/* The whole screen drawn for the sweep commands_h_shown gives (nothing before the first). */
void plot_h_draw(void);
/* The same sweep on a Smith chart: resistance and reactance circles, SWR 2, the trace, and the
 * lowest SWR marked and read out beside it. */
void plot_h_draw_smith(void);

#endif
