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
}

{
  Which display port an HDMI codec's pin is, as Linux's HDMI codec
  drivers map them (sound/hda/codecs/hdmi/intelhdmi.c: the models'
  vendor node and pin-to-port tables; atihdmi.c and nvhdmi.c take the
  pins in order).

  Intel: Haswell to Kaby Lake (vendor node 08h) and Gemini Lake /
  Cannon Lake (0Bh) have pins 05h-07h for ports B-D (1-3); Ice Lake,
  Jasper Lake and Elkhart Lake (vendor node 02h) the table 0, 4, 6, 8,
  0Ah, 0Bh; Tiger Lake, Alder Lake, Raptor Lake, Meteor Lake, Lunar Lake
  and later (02h) 4, 6, 8, 0Ah-0Fh. Before streaming, the codec's
  second and third pins and converters are enabled with the vendor verb
  (INTEL_EN_ALL_PIN_CVTS). Plain Pascal (tools/HdAudioTest).
}
unit Drivers.HdAudio.HdmiPorts;

{$mode objfpc}

interface

const
  IntelGetVendorVerb = $F81;
  IntelSetVendorVerb = $781;
  IntelEnableAllPins = $01;

type
  THdmiModel = (HdmiModelOther, HdmiModelIntelHaswell, HdmiModelIntelGeminiLake, HdmiModelIntelIceLake,
    HdmiModelIntelTigerLake, HdmiModelAmd, HdmiModelNvidia);

function HdmiModelOf(VendorId, DeviceId: Word): THdmiModel;
{ The node of Intel's vendor verbs, 0 for the others. }
function IntelVendorNode(Model: THdmiModel): LongWord;
{ The port of Pin (Index: its place among the codec's digital pins); -1
  if the model's table has none. }
function HdmiPinPort(Model: THdmiModel; DeviceId: Word; Pin: LongWord; Index: LongInt): LongInt;
function HdmiModelName(Model: THdmiModel): PChar;

implementation

const
  IceLakeMap: array[0..5] of LongWord = ($0, $4, $6, $8, $A, $B);
  TigerLakeMap: array[0..8] of LongWord = ($4, $6, $8, $A, $B, $C, $D, $E, $F);

function HdmiModelOf(VendorId, DeviceId: Word): THdmiModel;
begin
  Result := HdmiModelOther;
  case VendorId of
    $8086:
      case DeviceId of
        $2807, $2808, $2809, $280A, $280B: Result := HdmiModelIntelHaswell;
        $2800, $280C, $280D: Result := HdmiModelIntelGeminiLake;
        $280F, $281A, $281B: Result := HdmiModelIntelIceLake;
        $2812, $2814, $2815, $2816, $2818, $2819, $281C, $281D, $281E, $281F, $2820, $2822, $2823, $2824:
          Result := HdmiModelIntelTigerLake;
      end;
    $1002: Result := HdmiModelAmd;
    $10DE: Result := HdmiModelNvidia;
  end;
end;

function IntelVendorNode(Model: THdmiModel): LongWord;
begin
  case Model of
    HdmiModelIntelHaswell: Result := $08;
    HdmiModelIntelGeminiLake: Result := $0B;
    HdmiModelIntelIceLake, HdmiModelIntelTigerLake: Result := $02;
  else
    Result := 0;
  end;
end;

function IndexIn(Pin: LongWord; const Map: array of LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Map) do
    if Map[Index] = Pin then
      Exit(Index);
  Result := -1;
end;

function HdmiPinPort(Model: THdmiModel; DeviceId: Word; Pin: LongWord; Index: LongInt): LongInt;
var
  Base: LongWord;
begin
  case Model of
    HdmiModelIntelHaswell, HdmiModelIntelGeminiLake:
      begin
        { intel_base_nid: Ibex Peak and Valleyview start at 4. }
        if (DeviceId = $0054) or (DeviceId = $2804) or (DeviceId = $2882) then
          Base := 4
        else
          Base := 5;
        if (Pin < Base) or (Pin >= Base + 3) then
          Exit(-1);
        Result := LongInt(Pin - Base) + 1;
      end;
    HdmiModelIntelIceLake: Result := IndexIn(Pin, IceLakeMap);
    HdmiModelIntelTigerLake: Result := IndexIn(Pin, TigerLakeMap);
    { atihdmi_pin2port: pins from 3 in steps of 2. }
    HdmiModelAmd:
      if Pin >= 3 then
        Result := LongInt(Pin div 2) - 1
      else
        Result := -1;
  else
    Result := Index;
  end;
end;

function HdmiModelName(Model: THdmiModel): PChar;
begin
  case Model of
    HdmiModelIntelHaswell: Result := 'Intel Haswell to Kaby Lake';
    HdmiModelIntelGeminiLake: Result := 'Intel Gemini Lake';
    HdmiModelIntelIceLake: Result := 'Intel Ice Lake';
    HdmiModelIntelTigerLake: Result := 'Intel Tiger Lake and later';
    HdmiModelAmd: Result := 'AMD';
    HdmiModelNvidia: Result := 'NVIDIA';
  else
    Result := 'generic';
  end;
end;

end.
