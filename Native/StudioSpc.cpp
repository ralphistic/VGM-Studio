#include "StudioSpc.h"
#include "StudioSpcHook.h"
#include "Snes_Spc.h"
#include <algorithm>
#include <cmath>
#include <memory>
#include <unordered_map>

namespace {
struct Trace {
    studio_spc_dsp_callback callback = nullptr;
    void *context = nullptr;
    studio_spc_pcm_callback sink = nullptr;
    void *sink_context = nullptr;
    int capture_start = 0;
    int64_t base = 0;
    int64_t last = 0;
    std::unordered_map<int,studio_spc_pitch_edit> edits;
    int raw[8][2] = {};
    int volume[8][2] = {};
    bool replace[8] = {};
    int shift[8] = {};
    int note_id = 0;
    int hold_id = -1;
    int hold_voice = -1;
    int64_t end_clock = 0;
    bool silence_held = false;
    uint8_t logical[128] = {};
};
thread_local Trace *active = nullptr;
struct Scope {
    Trace *previous;
    explicit Scope(Trace *trace) : previous(active) { active = trace; }
    ~Scope() { active = previous; }
};
int write_pitch(Spc_Dsp *dsp, int voice) {
    const int low = active->raw[voice][0];
    const int high = active->raw[voice][1];
    const int original = low | ((high & 0x3f) << 8);
    const int tuned = std::min(0x3fff, static_cast<int>(std::lround(original * std::exp2(active->shift[voice] / 12.0))));
    dsp->write((voice << 4) | 2, tuned & 255);
    dsp->write((voice << 4) | 3, (tuned >> 8) | (high & 0xc0));
    return tuned | ((high & 0xc0) << 8);
}
const char *prepare_edits(Trace &trace, const studio_spc_pitch_edit *edits, int32_t count,
                          int32_t hold_id, int64_t end_clock, uint8_t silence_held) {
    if (count < 0 || count > 100000 || (count && !edits) || hold_id < -1 ||
        hold_id >= 100000 || end_clock < 0 || silence_held > 1) return "Invalid SPC edits";
    trace.hold_id = hold_id;
    trace.end_clock = end_clock;
    trace.silence_held = silence_held != 0;
    for (int i = 0; i < count; ++i) {
        const auto &edit = edits[i];
        if (edit.note_id < 0 || edit.semitones < -24 || edit.semitones > 24 ||
            (edit.mute_original != 0 && edit.mute_original != 1) ||
            !trace.edits.emplace(edit.note_id, edit).second) return "Invalid SPC pitch edit";
    }
    return nullptr;
}

const char *run(const void *data, int32_t size, int32_t frames, Trace &trace, uint8_t mute_mask, int16_t *out) {
    if (!data || size < 0x10180 || frames < 1 || frames > 32000 * 300)
        return "Invalid SPC trace input";
    std::unique_ptr<Snes_Spc> spc(new Snes_Spc);
    if (auto error = spc->init()) return error;
    if (auto error = spc->load_spc(data, size)) return error;
    if (mute_mask) spc->mute_voices(mute_mask);
    const auto bytes = static_cast<const uint8_t*>(data);
    for (int i = 0; i < 128; ++i) trace.logical[i] = bytes[0x10100 + i];
    for (int v = 0; v < 8; ++v) {
        trace.volume[v][0] = bytes[0x10100 + v * 16];
        trace.volume[v][1] = bytes[0x10101 + v * 16];
        trace.raw[v][0] = bytes[0x10102 + v * 16];
        trace.raw[v][1] = bytes[0x10103 + v * 16];
    }
    Scope scope(&trace);
    int16_t scratch[2048];
    for (int done = 0; done < frames;) {
        const int count = std::min(frames - done, 1024);
        if (auto error = spc->play(count * 2, out ? out + done * 2 : scratch)) return error;
        if (trace.sink && done + count > trace.capture_start) {
            const int begin = std::max(done, trace.capture_start);
            if (trace.sink(trace.sink_context, begin, scratch + (begin-done)*2, done+count-begin))
                return "SPC render stopped";
        }
        done += count;
        trace.base = static_cast<int64_t>(done) * 32;
    }
    return nullptr;
}
}

int studio_spc_dsp_write(Spc_Dsp *dsp, int clock, int address, uint8_t data) {
    if (!active || address < 0 || address > 0x7f) return data;
    const int64_t moment = std::max(active->last, active->base + clock);
    active->last = moment;
    if (active->callback) active->callback(active->context, moment, static_cast<uint8_t>(address), data);
    if (active->edits.empty() && active->hold_id < 0) return data;
    const int reg = address & 15, voice = address >> 4;
    active->logical[address] = data;
    const bool is_hold = active->hold_voice >= 0 && moment >= active->end_clock;
    if (is_hold && address == 0x5c) return data & ~(1 << active->hold_voice);
    if (is_hold && voice == active->hold_voice && reg <= 7) return dsp->read(address);
    if (reg == 0 || reg == 1) {
        active->volume[voice][reg] = data;
        if (active->replace[voice]) return 0;
    } else if (reg == 2 || reg == 3) {
        active->raw[voice][reg - 2] = data;
        if (active->shift[voice]) {
            const int tuned = write_pitch(dsp, voice);
            return (tuned >> ((reg - 2) * 8)) & 255;
        }
    } else if (address == 0x4c) {
        for (int v = 0; v < 8; ++v) if (data & (1 << v)) {
            const int id = active->note_id++;
            if (is_hold && active->hold_voice == v) {
                data &= static_cast<uint8_t>(~(1 << v));
                continue;
            }
            const bool target = active->hold_id == id;
            if (target) active->hold_voice = v;
            const auto it = active->edits.find(id);
            const int next = it == active->edits.end() ? 0 : it->second.semitones;
            const bool replacement = (target && active->silence_held) ||
                (it != active->edits.end() && it->second.mute_original);
            if (replacement != active->replace[v]) {
                active->replace[v] = replacement;
                dsp->write((v << 4), replacement ? 0 : active->volume[v][0]);
                dsp->write((v << 4) | 1, replacement ? 0 : active->volume[v][1]);
            }
            if (next != active->shift[v]) {
                active->shift[v] = next;
                write_pitch(dsp, v);
            }
        }
    }
    return data;
}

int studio_spc_dsp_read(int address, int actual) {
    if (!active) return actual;
    const int voice = address >> 4, reg = address & 15;
    if (active->hold_voice >= 0 && active->last >= active->end_clock &&
        (address == 0x5c || address == 0x4c || (voice == active->hold_voice && reg <= 7)))
        return active->logical[address];
    if (reg > 3) return actual;
    if (reg < 2) return active->replace[voice] ? active->volume[voice][reg] : actual;
    return active->shift[voice] ? active->raw[voice][reg - 2] : actual;
}

const char *studio_spc_trace(const void *data, int32_t size, int32_t frames,
                            studio_spc_dsp_callback callback, void *context) {
    if (!callback) return "Missing SPC trace callback";
    Trace trace;
    trace.callback = callback;
    trace.context = context;
    return run(data, size, frames, trace, 0, nullptr);
}

const char *studio_spc_render(const void *data, int32_t size, int32_t frames,
                             const studio_spc_pitch_edit *edits, int32_t count, uint8_t mute_mask, int16_t *out) {
    return studio_spc_render_hold(data, size, frames, edits, count, mute_mask, -1, 0, 0, out);
}

const char *studio_spc_render_hold(const void *data, int32_t size, int32_t frames,
                                  const studio_spc_pitch_edit *edits, int32_t count, uint8_t mute_mask,
                                  int32_t hold_id, int64_t end_clock, uint8_t silence_held, int16_t *out) {
    if (!out) return "Missing SPC output";
    Trace trace;
    if (auto err = prepare_edits(trace, edits, count, hold_id, end_clock, silence_held)) return err;
    return run(data, size, frames, trace, mute_mask, out);
}

const char *studio_spc_stream(const void *data, int32_t size, int32_t start, int32_t end,
                              const studio_spc_pitch_edit *edits, int32_t count, uint8_t mute_mask,
                              int32_t hold_id, int64_t end_clock, uint8_t silence_held,
                              studio_spc_pcm_callback callback, void *context) {
    if (!callback || start < 0 || end <= start) return "Invalid SPC output window";
    Trace trace;
    trace.sink = callback;
    trace.sink_context = context;
    trace.capture_start = start;
    if (auto err = prepare_edits(trace, edits, count, hold_id, end_clock, silence_held)) return err;
    return run(data, size, end, trace, mute_mask, nullptr);
}
