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
typedef struct studio_spc_pitch_edit {
    int32_t note_id;
    int32_t semitones;
    int32_t mute_original;
} studio_spc_pitch_edit;
/* Renders a separate emulator; untouched voices and original DSP effects still run. */
const char *studio_spc_render(const void *data, int32_t size, int32_t frames,
                             const studio_spc_pitch_edit *edits, int32_t edit_count, uint8_t mute_mask, int16_t *stereo);
/* A capture-only render: suppress the target voice's next key-off or key-on and
   freeze its controls after the original end. No time stretching is applied. */
const char *studio_spc_render_hold(const void *data, int32_t size, int32_t frames,
                                  const studio_spc_pitch_edit *edits, int32_t edit_count, uint8_t mute_mask,
                                  int32_t note_id, int64_t end_clock, uint8_t silence_held, int16_t *stereo);
#ifdef __cplusplus
}
#endif
#endif
