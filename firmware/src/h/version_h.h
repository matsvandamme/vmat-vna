/* The NanoVNA-H open firmware's version (docs/h-firmware.md). Its own numbering, apart from the
 * F V2's: "open-h-" so that no software takes it for the F V2's open firmware ("open-0.5.9-i5"),
 * hugen79's or DiSlord's. */
#ifndef VERSION_H_H
#define VERSION_H_H

#ifndef IMAGE
#define IMAGE 2
#endif

#define H_FW_VERSION "0.1.1"
#if IMAGE == 1
#define H_FW_VERSION_STRING "open-h-" H_FW_VERSION "-i1"
#define H_FW_DESCRIPTION "VMAT open firmware for the NanoVNA-H, image 1: USB and the ways back to DFU, no measurement"
#elif IMAGE == 2
#define H_FW_VERSION_STRING "open-h-" H_FW_VERSION "-i2"
#define H_FW_DESCRIPTION "VMAT open firmware for the NanoVNA-H, image 2: raw scans, no calibration"
#elif IMAGE == 3
#define H_FW_VERSION_STRING "open-h-" H_FW_VERSION "-i3"
#define H_FW_DESCRIPTION "VMAT open firmware for the NanoVNA-H, image 3: scans and calibration (kept in RAM until power-off)"
#elif IMAGE == 4
#define H_FW_VERSION_STRING "open-h-" H_FW_VERSION "-i4"
#define H_FW_DESCRIPTION "VMAT open firmware for the NanoVNA-H, image 4: scans, calibration and five saved slots"
#else
#define H_FW_VERSION_STRING "open-h-" H_FW_VERSION "-i5"
#define H_FW_DESCRIPTION "VMAT open firmware for the NanoVNA-H, image 5: image 4 and the sweep on its own screen"
#endif

#endif
