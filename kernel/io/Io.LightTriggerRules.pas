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
  The lights class's triggers as Linux names and drives them
  (drivers/leds/led-triggers.c and the triggers' own files; Documentation/
  leds/leds-class.rst): which triggers there are and, for those that
  follow a state, what state lights a light:

  - none (the light keeps what was set), default-on;
  - kbd-capslock, kbd-numlock, kbd-scrolllock: the keyboard's lock
    (input-leds' defaults, drivers/tty/vt/keyboard.c's triggers);
  - audio-mute, audio-micmute: the output's and the microphone's mute
    (ledtrig-audio.c);
  - disk-activity, disk-read, disk-write: a 30 ms blink at each request
    (ledtrig-disk.c's led_trigger_blink_oneshot);
  - per power supply (power_supply_leds.c), a battery's
    NAME-charging-or-full, NAME-charging, NAME-full and
    NAME-charging-blink-full-solid (blinking while charging, on when
    full), and NAME-online of the others.

  Plain Pascal; the host test (make device-classes-test) builds it.
}
unit Io.LightTriggerRules;

{$mode objfpc}

interface

const
  LightTriggerNameLength = 48;
  { The disk triggers' blink, on and off (ledtrig-disk.c: 30 ms). }
  DiskBlinkMilliseconds = 30;

type
  { TriggerHardware: the light's own hardware trigger (Linux's
    led_hw_trigger_type, such as cros-ec's "chromeos-auto"): the light's
    device drives it; LightTriggerKindOf never answers it. }
  TLightTriggerKind = (TriggerNone, TriggerDefaultOn, TriggerState, TriggerBlink, TriggerSupply, TriggerHardware);

  { What a power supply trigger follows. }
  TSupplyTriggerRule = (SupplyChargingOrFull, SupplyCharging, SupplyFull, SupplyChargingBlinkFullSolid,
    SupplyOnline);

  { How a light follows its trigger now. }
  TTriggerOutput = (TriggerOff, TriggerOn, TriggerBlinking);

{ Splits a supply trigger's name ("BAT0-charging") into the supply's name
  and its rule; False if it is not one. }
function ParseSupplyTrigger(Name: PChar; SupplyName: PChar; Capacity: LongInt; out Rule: TSupplyTriggerRule): Boolean;
{ The name of Rule's trigger for supply SupplyName. }
procedure SupplyTriggerName(SupplyName: PChar; Rule: TSupplyTriggerRule; Name: PChar; Capacity: LongInt);
{ What Rule shows for a supply whose status (POWER_SUPPLY_STATUS_*) and
  online state are those (power_supply_update_bat_leds and
  power_supply_update_gen_leds). }
function SupplyTriggerOutput(Rule: TSupplyTriggerRule; Status: LongInt; Online: Boolean): TTriggerOutput;
{ The kind of trigger Name is. }
function LightTriggerKindOf(Name: PChar): TLightTriggerKind;

implementation

uses
  Runtime.Text;

const
  { Linux's POWER_SUPPLY_STATUS_* (Io.PowerSupplyProperties). }
  StatusCharging = 1;
  StatusFull = 4;
  SupplySuffixes: array[TSupplyTriggerRule] of PChar = ('-charging-or-full', '-charging', '-full',
    '-charging-blink-full-solid', '-online');

function EndsWith(Text, Suffix: PChar; out Stem: PtrUInt): Boolean;
var
  TextLength_, SuffixLength: PtrUInt;
begin
  TextLength_ := TextLength(Text);
  SuffixLength := TextLength(Suffix);
  Stem := 0;
  if (SuffixLength = 0) or (TextLength_ <= SuffixLength) then
    Exit(False);
  Stem := TextLength_ - SuffixLength;
  Result := TextIsEqual(Text + Stem, Suffix);
end;

function ParseSupplyTrigger(Name: PChar; SupplyName: PChar; Capacity: LongInt; out Rule: TSupplyTriggerRule): Boolean;
var
  Candidate: TSupplyTriggerRule;
  Stem: PtrUInt;
  Best: PtrUInt;
begin
  Result := False;
  Rule := SupplyCharging;
  Best := 0;
  { The longest suffix that fits: "-charging-or-full" before "-full". }
  for Candidate := Low(TSupplyTriggerRule) to High(TSupplyTriggerRule) do
    if EndsWith(Name, SupplySuffixes[Candidate], Stem) and
       (TextLength(SupplySuffixes[Candidate]) > Best) then
    begin
      Best := TextLength(SupplySuffixes[Candidate]);
      Rule := Candidate;
      Result := True;
      if (SupplyName <> nil) and (Capacity > 0) then
      begin
        if Stem >= PtrUInt(Capacity) then
          Stem := Capacity - 1;
        CopyText(SupplyName, Name, Stem + 1);
      end;
    end;
end;

procedure SupplyTriggerName(SupplyName: PChar; Rule: TSupplyTriggerRule; Name: PChar; Capacity: LongInt);
var
  Length_: PtrUInt;
begin
  CopyText(Name, SupplyName, Capacity);
  Length_ := TextLength(Name);
  if Length_ < PtrUInt(Capacity) then
    CopyText(Name + Length_, SupplySuffixes[Rule], PtrUInt(Capacity) - Length_);
end;

function SupplyTriggerOutput(Rule: TSupplyTriggerRule; Status: LongInt; Online: Boolean): TTriggerOutput;
begin
  Result := TriggerOff;
  case Rule of
    SupplyChargingOrFull:
      if (Status = StatusCharging) or (Status = StatusFull) then
        Result := TriggerOn;
    SupplyCharging:
      if Status = StatusCharging then
        Result := TriggerOn;
    SupplyFull:
      if Status = StatusFull then
        Result := TriggerOn;
    SupplyChargingBlinkFullSolid:
      if Status = StatusFull then
        Result := TriggerOn
      else if Status = StatusCharging then
        Result := TriggerBlinking;
    SupplyOnline:
      if Online then
        Result := TriggerOn;
  end;
end;

function LightTriggerKindOf(Name: PChar): TLightTriggerKind;
var
  Rule: TSupplyTriggerRule;
begin
  if (Name = nil) or (Name[0] = #0) or TextIsEqual(Name, 'none') then
    Result := TriggerNone
  else if TextIsEqual(Name, 'default-on') then
    Result := TriggerDefaultOn
  else if TextIsEqual(Name, 'disk-activity') or TextIsEqual(Name, 'disk-read') or TextIsEqual(Name, 'disk-write') then
    Result := TriggerBlink
  else if ParseSupplyTrigger(Name, nil, 0, Rule) then
    Result := TriggerSupply
  else
    Result := TriggerState;
end;

end.
