/* The NanoVNA-H's settings page (image 5), as the F V2's: the touch calibration, the view, both
 * plots' formats, the averaging, the settling time and the Smith chart's layers, in the last page of the flash window
 * (after the five slots), written only when asked (`saveconfig`, the menu) and when the touch is
 * calibrated, loaded at the start. */
#ifndef SETTINGS_H_H
#define SETTINGS_H_H

/* The page's settings put in use (a missing or damaged page leaves the defaults). */
void settings_h_load(void);
/* The settings in use kept: NULL, or why not. */
const char *settings_h_save(void);

#endif
