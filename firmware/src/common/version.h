#ifndef VERSION_H
#define VERSION_H

#ifndef IMAGE
#define IMAGE 2
#endif

#define FW_VERSION "0.1.0"
#if IMAGE == 1
#define FW_VERSION_STRING "open-" FW_VERSION "-i1"
#define FW_DESCRIPTION "VMAT open firmware, image 1: display and USB only, no measurement"
#else
#define FW_VERSION_STRING "open-" FW_VERSION "-i2"
#define FW_DESCRIPTION "VMAT open firmware, image 2: receiver diagnostics, raw readings, no calibration"
#endif

#endif
