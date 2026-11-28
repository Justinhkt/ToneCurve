#include "DSP.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

enum { frames = 256 };
static float target[2*frames];

static void render(ToneDSP *dsp, float *source, int channels) {
    AudioBufferList in = {1, {{channels, frames*channels*sizeof(float), source}}};
    AudioBufferList out = {1, {{2, sizeof target, target}}};
    tone_render(dsp, &in, &out);
}

static void test_filters(void) {
    ToneDSP *dsp = tone_create(48000);
    tone_filter(dsp, 0, 1, 1500, 6, 1.2, 1);
    float source[2*frames];
    for (int i = 0; i < frames; ++i) source[2*i] = source[2*i+1] = 0.1*sin(2*M_PI*i/32);
    for (int block = 0; block < 12; ++block) render(dsp, source, 2);
    double l = 0, r = 0;
    for (int i = 0; i < frames; ++i) {
        l += target[2*i]*target[2*i]; r += target[2*i+1]*target[2*i+1];
    }
    assert(fabs(10*log10(l/r) - 6) < 0.01);
    assert(fabs(tone_response(1, 1500, 6, 1.2, 1500, 48000) - 6) < 1e-8);
    assert(tone_response(2, 200, 6, 0.707, 20, 48000) > 5.9);
    assert(tone_response(3, 4000, 6, 0.707, 15000, 48000) > 5.9);
    assert(tone_response(4, 250, 0, 0.707, 25, 48000) < -39);
    assert(tone_response(5, 2000, 0, 0.707, 15000, 48000) < -35);
    assert(tone_response(6, 1500, 0, 1, 1500, 48000) < -100);
    float spectrum[64]; tone_spectrum(dsp, spectrum);
    int peak = 0;
    for (int i = 1; i < 64; ++i) if(spectrum[i] > spectrum[peak]) peak = i;
    assert(peak >= 38 && peak <= 41 && spectrum[peak] > -25);
    tone_destroy(dsp);
}

static void test_mixer(void) {
    ToneDSP *dsp = tone_create(48000);
    tone_set_input_count(dsp, 3);
    tone_mix(dsp, 1, 0);
    tone_mix(dsp, 2, 0.5);
    float source[6*frames];
    for (int i = 0; i < frames; ++i) {
        const float channels[] = {0.1, 0.2, 0.7, 0.4, 0.3, 0.1};
        memcpy(source+6*i, channels, sizeof channels);
    }
    render(dsp, source, 6);
    for (int i = 0; i < frames; ++i) {
        assert(fabs(target[2*i]-0.25) < 1e-6);
        assert(fabs(target[2*i+1]-0.25) < 1e-6);
    }
    tone_controls(dsp, 0, -1, 0, 0);
    render(dsp, source, 6); render(dsp, source, 6);
    assert(fabs(target[500]-0.25) < 1e-6 && fabs(target[501]) < 1e-6);
    tone_destroy(dsp);
}

static void test_room(void) {
    ToneDSP *dsp = tone_create(48000);
    tone_controls(dsp, 0, 0, 2, 0.5);
    float source[2*frames] = {0.5, 0};
    render(dsp, source, 2);
    assert(fabs(target[0] - 0.4125) < 1e-6);
    memset(source, 0, sizeof source);
    double early = 0, cross = 0;
    for (int i = 0; i < 20; ++i) {
        render(dsp, source, 2);
        for (int j = 0; j < frames; ++j) {
            early = fmax(early, fabs(target[2*j]));
            cross = fmax(cross, fabs(target[2*j+1]));
        }
    }
    assert(early > 0.13 && cross > 0.08);
    tone_destroy(dsp);
}

static void test_au(void) {
    ToneDSP *dsp = tone_create(48000);
    AudioComponentDescription desc = {kAudioUnitType_Effect, kAudioUnitSubType_LowPassFilter,
                                      kAudioUnitManufacturer_Apple, 0, 0};
    assert(tone_add_effect(dsp, desc) == noErr);
    assert(tone_add_effect(dsp, desc) == noErr);
    assert(tone_effect_parameter(dsp, 0, 0, 400) == noErr);
    assert(tone_effect_parameter(dsp, 1, 0, 400) == noErr);
    float source[2*frames];
    for (int i = 0; i < frames; ++i) source[2*i] = source[2*i+1] = 0.5*sin(2*M_PI*i/8);
    for (int i = 0; i < 10; ++i) render(dsp, source, 2);
    assert(tone_effect_error(dsp) == noErr);
    assert(fabs(target[20]) < 0.001);
    tone_destroy(dsp);
}

int main(void) {
    test_filters(); test_mixer(); test_room(); test_au();
    puts("Studio DSP passed: six filter types, stereo, FFT, mixer, room, and two hosted Apple Audio Units.");
}
