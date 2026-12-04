#pragma once
#include <stdint.h>
void studio_spc_dsp_write(int clock, int address, uint8_t data);
#define SPC_DSP_WRITE_HOOK studio_spc_dsp_write
