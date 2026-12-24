{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The contents of libaudio.so: playing sound, the WAV file format and the
  voice engine.

  Compiling this unit compiles every unit of the library. Programs use
  the individual units:

    Audio.Formats    sample kinds and converting samples
    Audio.Device     the audio output device (/dev/audio): format,
                     volume, writing samples, draining
    Audio.Outputs    the outputs there are, their volumes and mutes,
                     and the default one
    Audio.EqualizerDesign  the output equalizer's bands, response and
                     text form; what the kernel is given
    Audio.EqualizerPresets  its built-in presets and defaults
    Audio.OutputEqualizers  the outputs' equalizers as they are kept
    Audio.Wave       reading and writing PCM WAV files
    Audio.Synthesis  generating tones
    Audio.Filters    state variable and one-pole filters
    Audio.EffectChain  the effect interface and a voice's chain of them
    Audio.Voices     source, submix and mastering voices; buffer queues
    Audio.Engine     the voice graph, processed on a thread of its own
                     or rendered offline
    Audio.Effects.*  built-in effects: Reverb, Echo, Equalizer, Dynamics
                     (volume meter and limiter)
    Audio.Spatial    3D audio: listener, emitters, panning, Doppler
    Audio.SoundEffects  sound effects synthesized from recipes
    Audio.EffectPlayer  sound effects fired and forgotten on a voice pool
}
unit Audio.Contents;

{$mode objfpc}

interface

uses
  Audio.Formats,
  Audio.Device,
  Audio.Outputs,
  Audio.EqualizerDesign,
  Audio.EqualizerPresets,
  Audio.OutputEqualizers,
  Audio.Wave,
  Audio.Synthesis,
  Audio.Filters,
  Audio.EffectChain,
  Audio.Voices,
  Audio.Engine,
  Audio.Effects.Dynamics,
  Audio.Effects.Echo,
  Audio.Effects.Equalizer,
  Audio.Effects.Reverb,
  Audio.Spatial,
  Audio.SoundEffects,
  Audio.EffectPlayer;

implementation

end.
