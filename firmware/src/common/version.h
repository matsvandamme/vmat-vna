#ifndef VERSION_H
#define VERSION_H

#ifndef IMAGE
#define IMAGE 3
#endif

#define FW_VERSION "0.2.0"
#if IMAGE == 1
#define FW_VERSION_STRING "open-" FW_VERSION "-i1"
#define FW_DESCRIPTION "VMAT open firmware, image 1: display and USB only, no measurement"
#elif IMAGE == 2
#define FW_VERSION_STRING "open-" FW_VERSION "-i2"
#define FW_DESCRIPTION "VMAT open firmware, image 2: receiver diagnostics, raw readings, no calibration"
#else
#define FW_VERSION_STRING "open-" FW_VERSION "-i3"
#define FW_DESCRIPTION "VMAT open firmware, image 3: sweeps and calibration (kept in RAM until power-off)"
#endif

#endif
