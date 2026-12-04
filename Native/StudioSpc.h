#ifndef VGM_STUDIO_SPC_H
#define VGM_STUDIO_SPC_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef void (*studio_spc_dsp_callback)(void *context, int64_t clocks, uint8_t address, uint8_t value);
/* Executes the SPC700 with original DSP behavior. Calls back only for this trace instance. */
const char *studio_spc_trace(const void *data, int32_t size, int32_t frames,
                            studio_spc_dsp_callback callback, void *context);
#ifdef __cplusplus
}
#endif
#endif
