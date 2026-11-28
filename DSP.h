#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioToolbox.h>

enum { ToneMaxBands = 32, ToneMaxApps = 12 };
typedef struct ToneDSP ToneDSP;
ToneDSP *tone_create(double sampleRate);
void tone_destroy(ToneDSP *dsp);
void tone_set(ToneDSP *dsp, int band, float value);
void tone_filter(ToneDSP *dsp, int index, int type, float hz, float gain, float q, int channels);
void tone_controls(ToneDSP *dsp, float preamp, float balance, int room, float mix);
void tone_mix(ToneDSP *dsp, int index, float level);
void tone_set_input_count(ToneDSP *dsp, int count);
void tone_diagnostics(ToneDSP *dsp, uint64_t *callbacks, float *peak);
void tone_spectrum(ToneDSP *dsp, float *values);
double tone_response(int type, double hz, double gain, double q, double at, double rate);
bool tone_supports_effect(AudioComponentDescription description);
OSStatus tone_add_effect(ToneDSP *dsp, AudioComponentDescription description);
OSStatus tone_effect_parameter(ToneDSP *dsp, int index, AudioUnitParameterID address, float value);
OSStatus tone_effect_error(ToneDSP *dsp);
void tone_render(ToneDSP *dsp, const AudioBufferList *input, AudioBufferList *output);
