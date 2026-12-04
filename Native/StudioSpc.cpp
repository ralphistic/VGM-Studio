#include "StudioSpc.h"
#include "StudioSpcHook.h"
#include "Snes_Spc.h"
#include <algorithm>
#include <memory>

namespace {
struct Trace {
    Trace(studio_spc_dsp_callback f, void *ctx) : callback(f), context(ctx) {}
    studio_spc_dsp_callback callback;
    void *context;
    int64_t base = 0;
    int64_t last = 0;
};
thread_local Trace *active = nullptr;
struct Scope {
    Trace *previous;
    explicit Scope(Trace *trace) : previous(active) { active = trace; }
    ~Scope() { active = previous; }
};
}

void studio_spc_dsp_write(int clock, int address, uint8_t data) {
    if (!active || address < 0 || address > 0x7f) return;
    const int64_t moment = std::max(active->last, active->base + clock);
    active->last = moment;
    active->callback(active->context, moment, static_cast<uint8_t>(address), data);
}

const char *studio_spc_trace(const void *data, int32_t size, int32_t frames,
                            studio_spc_dsp_callback callback, void *context) {
    if (!data || size < 0x10180 || !callback || frames < 1 || frames > 32000 * 60)
        return "Invalid SPC trace input";
    std::unique_ptr<Snes_Spc> spc(new Snes_Spc);
    if (auto error = spc->init()) return error;
    if (auto error = spc->load_spc(data, size)) return error;
    Trace trace{callback, context};
    Scope scope(&trace);
    short samples[2048];
    for (int done = 0; done < frames;) {
        const int count = std::min(frames - done, 1024);
        if (auto error = spc->play(count * 2, samples)) return error;
        done += count;
        trace.base = static_cast<int64_t>(done) * 32;
    }
    return nullptr;
}
