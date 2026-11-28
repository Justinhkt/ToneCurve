# ToneCurve 0.3.3

ToneCurve is a native, open-source macOS system audio workstation for playback EQ, mixing, and effects. Audio is processed locally.

## Download

[Download ToneCurve 0.3.3 for Apple silicon](https://github.com/Justinhkt/ToneCurve/raw/refs/heads/main/downloads/ToneCurve-Apple-Silicon.zip). This build is ad hoc-signed and has no Apple notarization.

## Run

Open ToneCurve.app, play audio through your Mac speakers or wired headphones, and turn on **Enable processing**. Allow **System Audio Recording** if requested. If access was previously denied, look under **System Settings → Privacy & Security → Screen & System Audio Recording**, then relaunch ToneCurve.

Click the waveform in the macOS menu bar to open the compact panel. It shares settings with the Studio window. Use **Open Studio** for numeric filter editing and preset management. Selecting a supported output in the compact panel changes the Mac’s default sound output.

Closing Studio leaves ToneCurve available from the menu bar. Turn off processing to bypass it, or use **Quit ToneCurve** in the compact panel. ToneCurve starts bypassed and keeps EQ settings and custom presets between launches. The Apple silicon build requires macOS 14.2 or later.

## Equalizer and presets

- **Basic** provides bass, midrange, and treble controls.
- **Graphic** provides ten fixed frequency bands.
- **Parametric** supports 32 filters, with bell, shelf, pass, and notch types. Each filter can target stereo, left, or right independently.
- Drag handles to adjust frequency and gain, or edit the numeric fields for precise values. The graph displays each channel’s calculated response and overlays a live post-effects spectrum when enabled.
- Save the active settings as a preset or import a parametric AutoEQ / Equalizer APO text file. To set an automatic rule, save a preset and use **Presets → Switch automatically** while the output or playback app is active. When multiple matching apps are playing, the rule for the first matching name in alphabetical order takes priority over the output rule.
- Use the preamp to add headroom when applying a boost.

## Mixer and effects

The mixer discovers audio-producing processes and controls up to 12 adjusted processes at once. A browser or another app with multiple audio processes can appear under its helper process names. Adjusted levels apply during the current launch.

Room simulation has three environments and a wet mix control. The effects panel can chain up to four installed, stereo-compatible Audio Unit v2 effects using their default settings. Audio Units that fail to render are bypassed. The chain is configured per launch.

The output must be an output-only mono or stereo device. Combined audio input/output devices and multichannel routing are outside this version’s support.

## Build and verify

Run `./build.sh` with Apple Command Line Tools on macOS. It builds an ad hoc-signed app for the current architecture and writes it next to the source folder. Run `./test.sh` from a normal Mac terminal session to test filter response, stereo separation, spectrum, mixer, room simulation, and an Apple Audio Unit chain with synthesized audio.

[Apple’s Core Audio taps documentation](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)

## Feedback

Use GitHub Issues to report a bug, ask a question, or suggest an improvement. Include your macOS version, ToneCurve version, and the steps to reproduce the issue. Keep personal information out of public reports.

## Disclaimer

ToneCurve is provided as is, without warranties. Use it at your own risk. To the extent permitted by applicable law, the author and contributors accept no responsibility or liability for any loss, damage, or other consequences arising from use of the software. See the [MIT License](LICENSE) for the full terms.
