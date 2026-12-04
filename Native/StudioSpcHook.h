#pragma once
#include <stdint.h>
class Spc_Dsp;
int studio_spc_dsp_write(Spc_Dsp*, int clock, int address, uint8_t data);
int studio_spc_dsp_read(int address, int actual);
// These macros run inside the pinned core's Snes_Spc member functions.
#define SPC_DSP_WRITE_HOOK(clock, address, value) data = studio_spc_dsp_write(&dsp, clock, address, value)
#define SPC_DSP_READ_HOOK(clock, address, value) value = studio_spc_dsp_read(address, value)
