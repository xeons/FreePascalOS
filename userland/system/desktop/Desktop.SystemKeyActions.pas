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
  What a keyboard's system keys do on the desktop (the shell takes them,
  Desktop.ShellKeys):

    Volume Up, Volume Down   the default output's volume by 5%, unmuted
    Mute                     the default output muted or not
    Brightness Up, Down      the backlight by a tenth (BacklightLevels'
                             StepBacklightLevel), never down to black
    Airplane mode            every radio soft blocked (rfkill), or
                             unblocked; without radio switches the
                             Wi-Fi radio off, or back on
    Sleep                    the computer suspended (Desktop.Locking)
    Power                    asks to shut down (Desktop.PowerActions)
    Calculator, Browser Home, My Computer   those programs

  Volume and brightness act at once and show their level a moment
  (Desktop.LevelIndicator); once it goes, the last level is kept for the
  next boot by the system settings service, so a held key writes the
  settings once.

  It says "key volume N", "key brightness N", "key airplane mode on|off",
  "key sleep", "key power", "brightness kept N" and "volume kept N".
}
unit Desktop.SystemKeyActions;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Desktop.ShellKeys,
  Desktop.LevelIndicator;

type
  TSystemKeyActions = class
  private
    FOwner: TControlWindow;
    FIndicator: TLevelIndicator;
    FVolumeChanged: Boolean;
    FBrightnessChanged: Boolean;
    FBrightness: LongWord;
    function Indicator: TLevelIndicator;
    procedure IndicatorGone;
    procedure StepVolume(Up: Boolean);
    procedure ToggleMute;
    procedure StepBrightness(Up: Boolean);
    procedure ToggleAirplaneMode;
  public
    constructor Create(Owner: TControlWindow);
    destructor Destroy; override;
    { True if Command is a system key's (and was carried out). }
    function Carry(Command: TShellCommand): Boolean;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Platform,
  Sys.RadioSwitches,
  Sys.SystemSettings,
  Sys.WirelessService,
  Audio.Outputs,
  BacklightLevels,
  Desktop.StartMenuOptions,
  Desktop.PowerActions,
  Desktop.Locking,
  Desktop.Programs,
  Desktop.Report;

const
  VolumeKeyStep = 5;

constructor TSystemKeyActions.Create(Owner: TControlWindow);
begin
  inherited Create;
  FOwner := Owner;
end;

destructor TSystemKeyActions.Destroy;
begin
  FIndicator.Free;
  inherited Destroy;
end;

{ Made when first needed: a desktop without these keys never has one. }
function TSystemKeyActions.Indicator: TLevelIndicator;
begin
  if FIndicator = nil then
  begin
    FIndicator := TLevelIndicator.CreateIndicator(FOwner);
    FIndicator.OnGone := @IndicatorGone;
  end;
  Result := FIndicator;
end;

{ The level shown has gone: what the keys changed is kept now. }
procedure TSystemKeyActions.IndicatorGone;
var
  Request: TSystemSettingsRequest;
  State: TAudioOutputState;
  Output: Integer;
begin
  if FVolumeChanged then
  begin
    FVolumeChanged := False;
    Output := DefaultAudioOutput;
    if DescribeAudioOutput(Output, State) then
    begin
      Request := NewSystemSettingsRequest(SystemRequestSetVolume);
      Request.Output := LongWord(Output);
      Request.Volume := State.Volume;
      if State.Muted then
        Request.Flags := SystemFlagMuted;
      if AskSystemSettings(Request) = ErrorNone then
        Say('volume kept ' + IntToStr(State.Volume));
    end;
  end;
  if FBrightnessChanged then
  begin
    FBrightnessChanged := False;
    Request := NewSystemSettingsRequest(SystemRequestSetBrightness);
    Request.PlatformValue := FBrightness;
    if AskSystemSettings(Request) = ErrorNone then
      Say('brightness kept ' + IntToStr(FBrightness));
  end;
end;

procedure TSystemKeyActions.StepVolume(Up: Boolean);
var
  State: TAudioOutputState;
  Output: Integer;
  Volume: LongInt;
begin
  Output := DefaultAudioOutput;
  if not DescribeAudioOutput(Output, State) then
  begin
    Indicator.ShowState('Volume', 'No output');
    Exit;
  end;
  Volume := State.Volume;
  if Up then
    Inc(Volume, VolumeKeyStep)
  else
    Dec(Volume, VolumeKeyStep);
  if Volume < 0 then
    Volume := 0;
  if Volume > 100 then
    Volume := 100;
  SetAudioOutputVolume(Output, Volume);
  if State.Muted then
    SetAudioOutputMuted(Output, False);
  FVolumeChanged := True;
  Say('key volume ' + IntToStr(Volume));
  Indicator.ShowLevel('Volume', Volume, False);
end;

procedure TSystemKeyActions.ToggleMute;
var
  State: TAudioOutputState;
  Output: Integer;
begin
  Output := DefaultAudioOutput;
  if not DescribeAudioOutput(Output, State) then
  begin
    Indicator.ShowState('Volume', 'No output');
    Exit;
  end;
  SetAudioOutputMuted(Output, not State.Muted);
  FVolumeChanged := True;
  Say('key mute ' + BoolToStr(not State.Muted, 'on', 'off'));
  Indicator.ShowLevel('Volume', State.Volume, not State.Muted);
end;

procedure TSystemKeyActions.StepBrightness(Up: Boolean);
var
  Platform: TAbiPlatformState;
  Level: LongWord;
begin
  if (GetPlatformState(Platform) <> ErrorNone) or ((Platform.Flags and PlatformHasBacklight) = 0) then
  begin
    Say('key brightness: no backlight');
    Indicator.ShowState('Brightness', 'Not adjustable');
    Exit;
  end;
  { Keys pressed quickly go on from the level asked last. }
  if FBrightnessChanged then
    Level := FBrightness
  else
    Level := Platform.BacklightLevel;
  Level := StepBacklightLevel(Level, Up);
  if SetBacklightLevel(Level) <> ErrorNone then
    Exit;
  FBrightness := Level;
  FBrightnessChanged := True;
  Say('key brightness ' + IntToStr(Level));
  Indicator.ShowLevel('Brightness', BacklightPercentOfLevel(Level), False);
end;

procedure TSystemKeyActions.ToggleAirplaneMode;
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  TurnOn: Boolean;
begin
  { rfkill's airplane mode: every radio (Wi-Fi and Bluetooth) blocked
    together, or unblocked. }
  if RadioSwitchesPresent then
  begin
    TurnOn := AirplaneModeIsOn;
    if BlockRadioType('all', not TurnOn) <> ErrorNone then
      Exit;
    Say('key airplane mode ' + BoolToStr(not TurnOn, 'on', 'off'));
    Indicator.ShowState('Airplane mode', BoolToStr(not TurnOn, 'On', 'Off'));
    Exit;
  end;
  Request := NewWirelessRequest(WirelessRequestStatus);
  if AskWirelessService(Request, Reply) <> ErrorNone then
  begin
    Indicator.ShowState('Airplane mode', 'No wireless');
    Exit;
  end;
  if Reply.State = ServiceStateNoAdapter then
  begin
    Indicator.ShowState('Airplane mode', 'No wireless');
    Exit;
  end;
  { Airplane mode is on while the radio is off. }
  TurnOn := Reply.State = ServiceStateRadioOff;
  Request := NewWirelessRequest(WirelessRequestSetRadio);
  if TurnOn then
    Request.Flags := WirelessServiceRadioOn;
  if AskWirelessService(Request, Reply) <> ErrorNone then
    Exit;
  Say('key airplane mode ' + BoolToStr(not TurnOn, 'on', 'off'));
  Indicator.ShowState('Airplane mode', BoolToStr(not TurnOn, 'On', 'Off'));
end;

function TSystemKeyActions.Carry(Command: TShellCommand): Boolean;
begin
  Result := True;
  case Command of
    ShellCommandVolumeUp: StepVolume(True);
    ShellCommandVolumeDown: StepVolume(False);
    ShellCommandMute: ToggleMute;
    ShellCommandBrightnessUp: StepBrightness(True);
    ShellCommandBrightnessDown: StepBrightness(False);
    ShellCommandAirplaneMode: ToggleAirplaneMode;
    ShellCommandSleep:
      begin
        Say('key sleep');
        SuspendComputer;
      end;
    ShellCommandPowerKey:
      begin
        Say('key power');
        CarryOutPowerAction(PowerShutDown);
      end;
    ShellCommandCalculator: StartCommand('calculator', '', 'Calculator');
    ShellCommandBrowser: StartCommand('browser', '', 'Browser');
    ShellCommandFiles: StartCommand('files', '', 'Files');
  else
    Result := False;
  end;
end;

end.
