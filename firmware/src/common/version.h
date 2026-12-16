#ifndef VERSION_H
#define VERSION_H

#ifndef IMAGE
#define IMAGE 4
#endif

#define FW_VERSION "0.5.12"
#if IMAGE == 1
#define FW_VERSION_STRING "open-" FW_VERSION "-i1"
#define FW_DESCRIPTION "VMAT open firmware, image 1: display and USB only, no measurement"
#elif IMAGE == 2
#define FW_VERSION_STRING "open-" FW_VERSION "-i2"
#define FW_DESCRIPTION "VMAT open firmware, image 2: receiver diagnostics, raw readings, no calibration"
#elif IMAGE == 3
#define FW_VERSION_STRING "open-" FW_VERSION "-i3"
#define FW_DESCRIPTION "VMAT open firmware, image 3: sweeps and calibration (kept in RAM until power-off)"
#elif IMAGE == 4
#define FW_VERSION_STRING "open-" FW_VERSION "-i4"
#define FW_DESCRIPTION "VMAT open firmware, image 4: sweeps, calibration and seven saved slots"
#else
#define FW_VERSION_STRING "open-" FW_VERSION "-i5"
#define FW_DESCRIPTION "VMAT open firmware, image 5: image 4 and the sweep on its own screen"
#endif

#endif
