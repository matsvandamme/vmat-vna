/* The simulated receiver's settings (tests/stub_engine.c). */
#ifndef STUB_ENGINE_H
#define STUB_ENGINE_H

#include <stdbool.h>

enum stub_dut { STUB_ANTENNA, STUB_OPEN, STUB_SHORT, STUB_LOAD, STUB_THRU };

extern int stub_measurements;
extern enum stub_dut stub_dut;
extern bool stub_errors;

/* The device's own S11 and S21 at f, whatever the error terms. */
void stub_truth(double f, double *s11r, double *s11i, double *s21r, double *s21i);

#endif
