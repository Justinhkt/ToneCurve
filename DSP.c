#include "DSP.h"
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { bins = 64, fftSize = 1024, maxFrames = 4096, maxEffects = 4 };

typedef struct { double b0, b1, b2, a1, a2; } Coefficients;
typedef struct {
    _Atomic uint64_t target;
    uint64_t current;
    Coefficients c;
    double z1[2], z2[2];
    int channels;
} Band;

typedef struct {
    AudioUnit unit;
    const float *source[2];
    AudioBufferList *output;
    float samples[2][maxFrames];
    UInt32 frames;
    bool failed;
} Effect;

struct ToneDSP {
    double rate;
    Band bands[ToneMaxBands];
    _Atomic float preamp, balance, wet, levels[ToneMaxApps+1], spectrum[bins];
    _Atomic int room;
    int inputCount;
    double left, right;
    float *delay;
    size_t delaySize, cursor;
    FFTSetup fft;
    float window[fftSize], history[fftSize], signal[fftSize];
    float real[fftSize/2], imag[fftSize/2];
    int historyCount;
    float dry[2][maxFrames];
    Effect effects[maxEffects];
    int effectCount;
    _Atomic OSStatus effectError;
    _Atomic uint64_t callbacks;
    _Atomic float inputPeak;
    double clock;
};

static Coefficients coefficients(int type, double hz, double gain, double q, double rate) {
    if (!type || hz >= 0.49 * rate) return (Coefficients){1, 0, 0, 0, 0};
    const double w = 2 * M_PI * hz / rate;
    const double cosine = cos(w), alpha = sin(w) / (2 * q);
    const double a = pow(10, gain / 40);
    double b0, b1, b2, a0 = 1 + alpha, a1 = -2*cosine, a2 = 1 - alpha;
    switch (type) {
    case 1:
        b0 = 1 + alpha*a; b1 = a1; b2 = 1 - alpha*a;
        a0 = 1 + alpha/a; a2 = 1 - alpha/a;
        break;
    case 2: {
        const double beta = 2*sqrt(a)*alpha;
        b0 = a*((a+1)-(a-1)*cosine+beta);
        b1 = 2*a*((a-1)-(a+1)*cosine);
        b2 = a*((a+1)-(a-1)*cosine-beta);
        a0 = (a+1)+(a-1)*cosine+beta;
        a1 = -2*((a-1)+(a+1)*cosine);
        a2 = (a+1)+(a-1)*cosine-beta;
        break;
    }
    case 3: {
        const double beta = 2*sqrt(a)*alpha;
        b0 = a*((a+1)+(a-1)*cosine+beta);
        b1 = -2*a*((a-1)+(a+1)*cosine);
        b2 = a*((a+1)+(a-1)*cosine-beta);
        a0 = (a+1)-(a-1)*cosine+beta;
        a1 = 2*((a-1)-(a+1)*cosine);
        a2 = (a+1)-(a-1)*cosine-beta;
        break;
    }
    case 4: b0 = b2 = (1+cosine)/2; b1 = -(1+cosine); break;
    case 5: b0 = b2 = (1-cosine)/2; b1 = 1-cosine; break;
    default: b0 = b2 = 1; b1 = a1; break;
    }
    return (Coefficients){b0/a0, b1/a0, b2/a0, a1/a0, a2/a0};
}

double tone_response(int type, double hz, double gain, double q, double at, double rate) {
    Coefficients c = coefficients(type, hz, gain, q, rate);
    double w = 2*M_PI*at/rate;
    double n = hypot(c.b0+c.b1*cos(w)+c.b2*cos(2*w), c.b1*sin(w)+c.b2*sin(2*w));
    double d = hypot(1+c.a1*cos(w)+c.a2*cos(2*w), c.a1*sin(w)+c.a2*sin(2*w));
    return 20*log10(fmax(1e-10, n/d));
}

ToneDSP *tone_create(double sampleRate) {
    ToneDSP *dsp = calloc(1, sizeof(*dsp));
    if (!dsp) return NULL;
    dsp->rate = sampleRate;
    dsp->left = dsp->right = 1;
    dsp->inputCount = 1;
    dsp->delaySize = (size_t)(sampleRate * 0.23) + 1;
    dsp->delay = calloc(dsp->delaySize * 2, sizeof(float));
    dsp->fft = vDSP_create_fftsetup(10, kFFTRadix2);
    if (!dsp->delay || !dsp->fft) { tone_destroy(dsp); return NULL; }
    vDSP_hann_window(dsp->window, fftSize, vDSP_HANN_NORM);
    for (int i = 0; i < ToneMaxBands; ++i) atomic_init(&dsp->bands[i].target, 0);
    for (int i = 0; i < ToneMaxApps+1; ++i) atomic_init(&dsp->levels[i], 1);
    for (int i = 0; i < bins; ++i) atomic_init(&dsp->spectrum[i], -96);
    atomic_init(&dsp->preamp, 0);
    atomic_init(&dsp->balance, 0);
    atomic_init(&dsp->wet, 0);
    atomic_init(&dsp->room, 0);
    atomic_init(&dsp->effectError, 0);
    atomic_init(&dsp->callbacks, 0);
    atomic_init(&dsp->inputPeak, 0);
    return dsp;
}

void tone_destroy(ToneDSP *dsp) {
    if (!dsp) return;
    for (int i = 0; i < dsp->effectCount; ++i) {
        AudioUnitUninitialize(dsp->effects[i].unit);
        AudioComponentInstanceDispose(dsp->effects[i].unit);
        free(dsp->effects[i].output);
    }
    if (dsp->fft) vDSP_destroy_fftsetup(dsp->fft);
    free(dsp->delay);
    free(dsp);
}

void tone_filter(ToneDSP *dsp, int index, int type, float hz, float gain, float q, int channels) {
    if (index < 0 || index >= ToneMaxBands) return;
    uint64_t value = type ? ((uint64_t)type << 56) | ((uint64_t)channels << 52) |
        ((uint64_t)lroundf(hz * 10) << 32) | ((uint64_t)lroundf((gain + 30) * 100) << 16) |
        (uint64_t)lroundf(q * 1000) : 0;
    atomic_store_explicit(&dsp->bands[index].target, value, memory_order_relaxed);
}

void tone_set(ToneDSP *dsp, int band, float value) {
    static const float frequencies[] = {31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
    if (band == 10) atomic_store_explicit(&dsp->preamp, value, memory_order_relaxed);
    else if (band >= 0 && band < 10) tone_filter(dsp, band, value == 0 ? 0 : 1, frequencies[band], value, 1.414, 3);
}

void tone_controls(ToneDSP *dsp, float preamp, float balance, int room, float mix) {
    atomic_store_explicit(&dsp->preamp, preamp, memory_order_relaxed);
    atomic_store_explicit(&dsp->balance, balance, memory_order_relaxed);
    atomic_store_explicit(&dsp->room, room, memory_order_relaxed);
    atomic_store_explicit(&dsp->wet, mix, memory_order_relaxed);
}

void tone_mix(ToneDSP *dsp, int index, float level) {
    if (index >= 0 && index <= ToneMaxApps)
        atomic_store_explicit(&dsp->levels[index], level, memory_order_relaxed);
}

void tone_set_input_count(ToneDSP *dsp, int count) { dsp->inputCount = count; }

void tone_diagnostics(ToneDSP *dsp, uint64_t *callbacks, float *peak) {
    *callbacks = atomic_load_explicit(&dsp->callbacks, memory_order_relaxed);
    *peak = atomic_load_explicit(&dsp->inputPeak, memory_order_relaxed);
}

void tone_spectrum(ToneDSP *dsp, float *values) {
    for (int i = 0; i < bins; ++i) values[i] = atomic_load_explicit(&dsp->spectrum[i], memory_order_relaxed);
}

static void analyze(ToneDSP *dsp) {
    DSPSplitComplex split = {dsp->real, dsp->imag};
    vDSP_vmul(dsp->history, 1, dsp->window, 1, dsp->signal, 1, fftSize);
    vDSP_ctoz((const DSPComplex *)dsp->signal, 2, &split, 1, fftSize/2);
    vDSP_fft_zrip(dsp->fft, &split, 1, 10, FFT_FORWARD);
    for (int i = 0; i < bins; ++i) {
        double frequency = 20 * pow(1000, (double)i/(bins-1));
        int bin = (int)lround(frequency * fftSize / dsp->rate);
        float value = -96;
        if (bin > 0 && bin < fftSize/2) {
            double amplitude = hypot(split.realp[bin], split.imagp[bin]) / (fftSize/2);
            value = fmax(-96, fmin(0, 20*log10(fmax(1e-8, amplitude))));
        }
        atomic_store_explicit(&dsp->spectrum[i], value, memory_order_relaxed);
    }
}

static OSStatus pull(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                     UInt32 bus, UInt32 frames, AudioBufferList *list) {
    (void)flags; (void)time; (void)bus;
    Effect *effect = context;
    if (!list || frames > effect->frames || list->mNumberBuffers != 2) return kAudioUnitErr_TooManyFramesToProcess;
    for (int ch = 0; ch < 2; ++ch) {
        if (list->mBuffers[ch].mData)
            memcpy(list->mBuffers[ch].mData, effect->source[ch], frames * sizeof(float));
        else list->mBuffers[ch].mData = (void *)effect->source[ch];
        list->mBuffers[ch].mDataByteSize = frames * sizeof(float);
    }
    return noErr;
}

bool tone_supports_effect(AudioComponentDescription description) {
    return !(description.componentFlags & (kAudioComponentFlag_IsV3AudioUnit | kAudioComponentFlag_RequiresAsyncInstantiation));
}

OSStatus tone_add_effect(ToneDSP *dsp, AudioComponentDescription description) {
    if (dsp->effectCount == maxEffects) return kAudioUnitErr_TooManyFramesToProcess;
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (!component) return kAudio_ParamError;
    Effect *effect = &dsp->effects[dsp->effectCount];
    effect->output = calloc(1, offsetof(AudioBufferList, mBuffers) + 2*sizeof(AudioBuffer));
    if (!effect->output) return memFullErr;
    OSStatus status = AudioComponentInstanceNew(component, &effect->unit);
    AudioStreamBasicDescription format = {
        .mSampleRate = dsp->rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4,
        .mChannelsPerFrame = 2, .mBitsPerChannel = 32
    };
    AURenderCallbackStruct callback = {pull, effect};
    UInt32 frames = maxFrames;
    if (!status) status = AudioUnitSetProperty(effect->unit, kAudioUnitProperty_StreamFormat,
        kAudioUnitScope_Input, 0, &format, sizeof(format));
    if (!status) status = AudioUnitSetProperty(effect->unit, kAudioUnitProperty_StreamFormat,
        kAudioUnitScope_Output, 0, &format, sizeof(format));
    if (!status) status = AudioUnitSetProperty(effect->unit, kAudioUnitProperty_MaximumFramesPerSlice,
        kAudioUnitScope_Global, 0, &frames, sizeof(frames));
    if (!status) status = AudioUnitSetProperty(effect->unit, kAudioUnitProperty_SetRenderCallback,
        kAudioUnitScope_Input, 0, &callback, sizeof(callback));
    if (!status) status = AudioUnitInitialize(effect->unit);
    if (status) {
        if (effect->unit) AudioComponentInstanceDispose(effect->unit);
        free(effect->output);
        *effect = (Effect){0};
        return status;
    }
    ++dsp->effectCount;
    return noErr;
}

OSStatus tone_effect_parameter(ToneDSP *dsp, int index, AudioUnitParameterID address, float value) {
    if (index < 0 || index >= dsp->effectCount) return kAudio_ParamError;
    return AudioUnitSetParameter(dsp->effects[index].unit, address, kAudioUnitScope_Global, 0, value, 0);
}

OSStatus tone_effect_error(ToneDSP *dsp) {
    return atomic_load_explicit(&dsp->effectError, memory_order_relaxed);
}

typedef struct { float *data; UInt32 stride, frames; } Channel;

static void channels(const AudioBufferList *list, Channel *result, int count) {
    int index = 0;
    for (UInt32 i = 0; i < list->mNumberBuffers && index < count; ++i) {
        AudioBuffer buffer = list->mBuffers[i];
        for (UInt32 j = 0; j < buffer.mNumberChannels && index < count; ++j) {
            if (buffer.mData) result[index] = (Channel){
                (float *)buffer.mData + j, buffer.mNumberChannels,
                buffer.mDataByteSize / sizeof(float) / buffer.mNumberChannels
            };
            ++index;
        }
    }
}

void tone_render(ToneDSP *dsp, const AudioBufferList *input, AudioBufferList *output) {
    Channel in[2*(ToneMaxApps+1)] = {0}, out[2] = {0};
    channels(input, in, 2*dsp->inputCount);
    channels(output, out, 2);
    for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
        AudioBuffer buffer = output->mBuffers[i];
        if (buffer.mData) memset(buffer.mData, 0, buffer.mDataByteSize);
    }
    if (!out[0].frames) return;
    float peak = 0;
    int used[ToneMaxBands], count = 0;
    for (int i = 0; i < ToneMaxBands; ++i) {
        Band *band = &dsp->bands[i];
        uint64_t key = atomic_load_explicit(&band->target, memory_order_relaxed);
        if (key != band->current) {
            int type = (int)(key >> 56);
            band->c = coefficients(type, ((key >> 32) & 0xFFFFF) / 10.0,
                ((key >> 16) & 0xFFFF) / 100.0 - 30, (key & 0xFFFF) / 1000.0, dsp->rate);
            band->channels = (key >> 52) & 3;
            if (!key || !band->current || ((key ^ band->current) >> 52)) {
                memset(band->z1, 0, sizeof(band->z1));
                memset(band->z2, 0, sizeof(band->z2));
            }
            band->current = key;
        }
        if (key) used[count++] = i;
    }
    const double preamp = pow(10, atomic_load_explicit(&dsp->preamp, memory_order_relaxed) / 20.0);
    const double balance = atomic_load_explicit(&dsp->balance, memory_order_relaxed);
    const double leftStep = (preamp * (1-fmax(0,balance)) - dsp->left) / out[0].frames;
    const double rightStep = (preamp * (1+fmin(0,balance)) - dsp->right) / out[0].frames;
    const int room = atomic_load_explicit(&dsp->room, memory_order_relaxed);
    const double wet = room ? atomic_load_explicit(&dsp->wet, memory_order_relaxed) : 0;
    const size_t early = (size_t)(dsp->rate*(0.010+0.014*room));
    const size_t late = (size_t)(dsp->rate*(0.017+0.030*room));
    float levels[ToneMaxApps+1];
    for (int i = 0; i < dsp->inputCount; ++i)
        levels[i] = atomic_load_explicit(&dsp->levels[i], memory_order_relaxed);

    for (UInt32 offset = 0; offset < out[0].frames;) {
        UInt32 frames = out[0].frames - offset;
        if (frames > maxFrames) frames = maxFrames;
        for (UInt32 frame = 0; frame < frames; ++frame) {
            const UInt32 sourceFrame = offset + frame;
            dsp->left += leftStep; dsp->right += rightStep;
            double pair[2] = {0};
            for (int ch = 0; ch < 2; ++ch) {
                double sample = 0;
                for (int source = 0; source < dsp->inputCount; ++source) {
                    Channel channel = in[source*2+ch];
                    if (sourceFrame < channel.frames)
                        sample += levels[source] * channel.data[sourceFrame*channel.stride];
                }
                peak = fmaxf(peak, (float)fabs(sample));
                for (int i = 0; i < count; ++i) {
                    Band *band = &dsp->bands[used[i]];
                    if (!(band->channels & (1 << ch))) continue;
                    Coefficients c = band->c;
                    double filtered = c.b0 * sample + band->z1[ch];
                    band->z1[ch] = c.b1 * sample - c.a1 * filtered + band->z2[ch];
                    band->z2[ch] = c.b2 * sample - c.a2 * filtered;
                    sample = filtered;
                }
                pair[ch] = (ch == 0 ? dsp->left : dsp->right) * sample;
            }
            size_t a = (dsp->cursor + dsp->delaySize - early) % dsp->delaySize;
            size_t b = (dsp->cursor + dsp->delaySize - late) % dsp->delaySize;
            for (int ch = 0; ch < 2; ++ch) {
                double tail = 0.55*dsp->delay[2*a+ch] + 0.35*dsp->delay[2*b+(1-ch)];
                dsp->delay[2*dsp->cursor+ch] = (float)(pair[ch] + (wet > 0 ? 0.28*tail : 0));
                dsp->dry[ch][frame] = (float)((1-0.35*wet)*pair[ch] + wet*tail);
            }
            if (++dsp->cursor == dsp->delaySize) dsp->cursor = 0;
        }
        const float *samples[2] = {dsp->dry[0], dsp->dry[1]};
        AudioTimeStamp timestamp = {.mSampleTime = dsp->clock, .mFlags = kAudioTimeStampSampleTimeValid};
        for (int i = 0; i < dsp->effectCount; ++i) {
            Effect *effect = &dsp->effects[i];
            if (effect->failed) continue;
            effect->frames = frames;
            effect->output->mNumberBuffers = 2;
            for (int ch = 0; ch < 2; ++ch) {
                effect->source[ch] = samples[ch];
                effect->output->mBuffers[ch] = (AudioBuffer){1, frames * sizeof(float), effect->samples[ch]};
            }
            AudioUnitRenderActionFlags flags = 0;
            OSStatus status = AudioUnitRender(effect->unit, &flags, &timestamp, 0, frames, effect->output);
            if (!status && effect->output->mNumberBuffers == 2 &&
                effect->output->mBuffers[0].mData && effect->output->mBuffers[1].mData &&
                effect->output->mBuffers[0].mDataByteSize >= frames * sizeof(float) &&
                effect->output->mBuffers[1].mDataByteSize >= frames * sizeof(float)) {
                for (int ch = 0; ch < 2; ++ch) samples[ch] = effect->output->mBuffers[ch].mData;
            } else {
                effect->failed = true;
                atomic_store_explicit(&dsp->effectError, status ? status : kAudioUnitErr_FormatNotSupported, memory_order_relaxed);
            }
        }
        for (UInt32 frame = 0; frame < frames; ++frame) {
            const float left = samples[0][frame], right = samples[1][frame];
            dsp->history[dsp->historyCount++] = (fabsf(left) >= fabsf(right)) ? left : right;
            if (dsp->historyCount == fftSize) { analyze(dsp); dsp->historyCount = 0; }
            const UInt32 index = offset + frame;
            float first = out[1].data ? left : (left + right)*0.5f;
            out[0].data[index*out[0].stride] = fmaxf(-1, fminf(1, first));
            if (index < out[1].frames) out[1].data[index*out[1].stride] = fmaxf(-1, fminf(1, right));
        }
        dsp->clock += frames;
        offset += frames;
    }
    atomic_fetch_add_explicit(&dsp->callbacks, 1, memory_order_relaxed);
    atomic_store_explicit(&dsp->inputPeak, peak, memory_order_relaxed);
}
