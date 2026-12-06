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
  The Processors page's Startup tab: the scheduler's settings that only
  a new boot can change, kept as kernel options in the boot volume's
  options file (Util.BootOptions: FreePascalOS/options.txt, or a
  Raspberry Pi's cmdline.txt) - the processors kept for the threads
  that name them (isolcpus: never processor 0) and the share of each
  second real-time threads may take (realtimelimit). It shows what this
  boot started with and what the next one will; Apply writes them
  through the system settings service as an administrator. Without a
  boot volume to write to (a network boot takes the server's options)
  the settings are shown with where to set them.

  The default timer slack has no setting of its own: each thread's comes
  from its quality of service (Kernel.TimerSlack).
}
unit ControlPanel.BootOptionsTab;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.EditBox,
  Controls.Toggles,
  Controls.NumericUpDown;

type
  TBootOptionsTab = class(TControl)
  private
    FWindow: TControlWindow;
    FIsolatedEdit: TEditBox;
    FIsolatedNow: TLabel;
    FLimited: TCheckBox;
    FLimitPercent: TNumericUpDown;
    FLimitNow: TLabel;
    FWhere: TLabel;
    FWhen: TLabel;
    FLoadedIsolated: string;
    FLoadedLimit: string;
    FBootFile: string;
    FOnChange: TControlEvent;
    FLoading: Boolean;
    procedure Edited(Sender: TControl);
    procedure LimitedChanged(Sender: TControl);
    function AddLabel(ALeft, ATop, AWidth: LongInt; const ACaption: string): TLabel;
    function LimitText: string;
  public
    constructor CreateTab(AParent: TControl; AWindow: TControlWindow);
    procedure Load;
    function Modified: Boolean;
    { Writes the options that changed; False (after saying why) if not. }
    function Apply: Boolean;
    procedure TellPlaces;
    property OnEdited: TControlEvent read FOnChange write FOnChange;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.KernelOptions,
  Sys.Processors,
  Sys.SystemSettings,
  Util.BootOptions,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Report;

const
  Left = 8;
  FieldLeft = 200;
  DefaultLimitPercent = 95;

function TBootOptionsTab.AddLabel(ALeft, ATop, AWidth: LongInt; const ACaption: string): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.ShowsMnemonic := False;
  Result.Text := ACaption;
  Result.SetBounds(ALeft, ATop, AWidth, 17);
end;

constructor TBootOptionsTab.CreateTab(AParent: TControl; AWindow: TControlWindow);
var
  Caption: TLabel;
begin
  inherited Create(AParent);
  FWindow := AWindow;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Isolated processors:';
  Caption.SetBounds(Left, 12, FieldLeft - Left - 4, 18);
  FIsolatedEdit := TEditBox.Create(Self);
  FIsolatedEdit.SetBounds(FieldLeft, 9, 96, 22);
  FIsolatedEdit.OnChange := @Edited;
  AddLabel(FieldLeft + 102, 12, 110, 'such as 2-3,6');
  AddLabel(Left + 12, 36, 400, 'Only threads that name them run there; nothing else, no device');
  AddLabel(Left + 12, 52, 400, 'interrupts (isolcpus=). Never processor 0.');
  FIsolatedNow := AddLabel(Left + 12, 70, 400, '');
  FLimited := TCheckBox.Create(Self);
  FLimited.Text := '&Real-time threads may take';
  FLimited.SetBounds(Left, 100, FieldLeft - Left - 4, 18);
  FLimited.OnChange := @LimitedChanged;
  FLimitPercent := TNumericUpDown.Create(Self);
  FLimitPercent.SetBounds(FieldLeft, 98, 64, 22);
  FLimitPercent.SetRange(1, 99);
  FLimitPercent.OnValueChanged := @Edited;
  AddLabel(FieldLeft + 70, 101, 160, '% of each second');
  AddLabel(Left + 12, 124, 400, 'The safety net that keeps real-time threads from taking a');
  AddLabel(Left + 12, 140, 400, 'processor wholly (realtimelimit=); off: no limit.');
  FLimitNow := AddLabel(Left + 12, 158, 400, '');
  FWhere := AddLabel(Left, 190, 410, '');
  FWhen := AddLabel(Left, 207, 410, '');
  { What the system says (the lists, the boot volume's path) wraps to the
    width, moving what is below down. }
  ReflowsWrappedChildren := True;
  FIsolatedNow.WordWrap := True;
  FLimitNow.WordWrap := True;
  FWhere.WordWrap := True;
  FWhen.WordWrap := True;
  FIsolatedNow.Anchors := [akLeft, akTop, akRight];
  FLimitNow.Anchors := [akLeft, akTop, akRight];
  FWhere.Anchors := [akLeft, akTop, akRight];
  FWhen.Anchors := [akLeft, akTop, akRight];
end;

procedure TBootOptionsTab.Edited(Sender: TControl);
begin
  if not FLoading and Assigned(FOnChange) then
    FOnChange(Self);
end;

procedure TBootOptionsTab.LimitedChanged(Sender: TControl);
begin
  FLimitPercent.Enabled := FLimited.Checked;
  Edited(Sender);
end;

function NowText(const Name, Default: string): string;
var
  Value: string;
begin
  if GetKernelOption(Name, Value) and (Value <> '') then
    Result := Value
  else
    Result := Default;
end;

procedure TBootOptionsTab.Load;
var
  Value: string;
  Percent: LongInt;
begin
  FLoading := True;
  try
    FBootFile := BootOptionsFile;
    if not ReadBootOption('isolcpus', FLoadedIsolated) then
      FLoadedIsolated := '';
    if not ReadBootOption('realtimelimit', FLoadedLimit) then
      FLoadedLimit := '';
    if FBootFile = '' then
    begin
      { Nothing to write to: what this boot has. }
      GetKernelOption('isolcpus', FLoadedIsolated);
      GetKernelOption('realtimelimit', FLoadedLimit);
    end;
    FIsolatedEdit.Text := FLoadedIsolated;
    Value := FLoadedLimit;
    if (Value = '') or not TryStrToInt(Value, Percent) then
      Percent := DefaultLimitPercent;
    FLimited.Checked := (Percent > 0) and (Percent < 100);
    if FLimited.Checked then
      FLimitPercent.Value := Percent
    else
      FLimitPercent.Value := DefaultLimitPercent;
    FLimitPercent.Enabled := FLimited.Checked;
    FIsolatedNow.Text := 'This boot: ' + NowText('isolcpus', 'none') + '.';
    FLimitNow.Text := 'This boot: ' + NowText('realtimelimit', IntToStr(DefaultLimitPercent)) + '%.';
    if FBootFile <> '' then
    begin
      FWhere.Text := 'Kept in ' + FBootFile + ':';
      FWhen.Text := 'takes effect after a restart.';
    end
    else
    begin
      FWhere.Text := 'No boot volume to write to (a network boot?):';
      FWhen.Text := 'set them in options.txt where the machine boots from.';
    end;
    FIsolatedEdit.Enabled := FBootFile <> '';
    FLimited.Enabled := FBootFile <> '';
    if FBootFile = '' then
      FLimitPercent.Enabled := False;
  finally
    FLoading := False;
  end;
end;

function TBootOptionsTab.LimitText: string;
begin
  if FLimited.Checked then
    Result := IntToStr(FLimitPercent.IntegerValue)
  else
    Result := '100';
end;

function TBootOptionsTab.Modified: Boolean;
var
  Loaded: string;
begin
  Loaded := FLoadedLimit;
  if Loaded = '' then
    Loaded := IntToStr(DefaultLimitPercent);
  Result := (Trim(FIsolatedEdit.Text) <> FLoadedIsolated) or (LimitText <> Loaded);
end;

function SendOption(Window: TControlWindow; const Word: string): LongInt;
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetBootOption);
  SetRequestText(Request.Text, Word);
  Result := SendAsAdministrator(Window, Request);
end;

function TBootOptionsTab.Apply: Boolean;
var
  Isolated: string;
  Mask: TProcessorMask;
  Error: LongInt;
  Loaded: string;
begin
  Result := True;
  Isolated := Trim(FIsolatedEdit.Text);
  if Isolated <> FLoadedIsolated then
  begin
    if (Isolated <> '') and (not ParseProcessorList(Isolated, Mask) or MaskHas(Mask, 0)) then
    begin
      ShowMessageBox('Processors', 'Isolated processors are a list such as 2-3,6, without processor 0.', MessageOk,
        SignError, FWindow);
      Exit(False);
    end;
    Error := SendOption(FWindow, 'isolcpus=' + Isolated);
    if Error <> ErrorNone then
    begin
      if Error <> ErrorInterrupted then
        ShowMessageBox('Processors', 'The isolated processors could not be kept.'#10 + RefusalText(Error), MessageOk,
          SignError, FWindow);
      Exit(False);
    end;
    FLoadedIsolated := Isolated;
    Say('applied isolcpus ' + Isolated);
  end;
  Loaded := FLoadedLimit;
  if Loaded = '' then
    Loaded := IntToStr(DefaultLimitPercent);
  if LimitText <> Loaded then
  begin
    Error := SendOption(FWindow, 'realtimelimit=' + LimitText);
    if Error <> ErrorNone then
    begin
      if Error <> ErrorInterrupted then
        ShowMessageBox('Processors', 'The real-time limit could not be kept.'#10 + RefusalText(Error), MessageOk,
          SignError, FWindow);
      Exit(False);
    end;
    FLoadedLimit := LimitText;
    Say('applied realtimelimit ' + LimitText);
  end;
end;

procedure TBootOptionsTab.TellPlaces;
begin
  SayControlPlace('boot-isolated', FWindow, FIsolatedEdit);
  SayControlPlace('boot-realtime-limited', FWindow, FLimited);
  Say('boot-file ' + FBootFile);
end;

end.
