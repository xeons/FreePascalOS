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
  A channel's properties: its records and size now (read only), and how
  much it keeps - its largest size in MiB and how many days it keeps
  records (0: as long as there is room). OK asks the log service to
  keep to them, which administrators alone may; a refusal or a value
  out of range is said in a message box and the dialog stays.
}
unit LogViewer.PropertiesDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Logging.Client;

{ Shows the properties of Channel (as the service listed it); True when
  new limits were kept. }
function ShowChannelProperties(const Channel: TLogChannelInfo; Client: TLogClient; Owner: TWindow): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.LogProtocol,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.EditBox,
  Controls.MessageBoxes,
  LogViewer.ChannelTree;

type
  TPropertiesDialog = class(TDialog)
  private
    FChannel: TLogChannelInfo;
    FClient: TLogClient;
    FSizeBox: TEditBox;
    FDaysBox: TEditBox;
    FKept: Boolean;
    procedure AddRow(const Caption, Value: string; Top: LongInt);
    procedure OkClicked(Sender: TControl);
  public
    constructor CreateFor(const Channel: TLogChannelInfo; Client: TLogClient; AOwner: TWindow);
    property Kept: Boolean read FKept;
  end;

const
  DialogWidth = 380;
  DialogHeight = 236;
  MebiByte = 1024 * 1024;

procedure TPropertiesDialog.AddRow(const Caption, Value: string; Top: LongInt);
var
  Name: TLabel;
  Shown: TLabel;
begin
  Name := TLabel.Create(Root);
  Name.Text := Caption;
  Name.SetBounds(16, Top, 150, 20);
  Shown := TLabel.Create(Root);
  Shown.Text := Value;
  Shown.SetBounds(170, Top, DialogWidth - 186, 20);
end;

constructor TPropertiesDialog.CreateFor(const Channel: TLogChannelInfo; Client: TLogClient; AOwner: TWindow);
var
  SizeLabel: TLabel;
  DaysLabel: TLabel;
  Note: TLabel;
  Ok: TControl;
begin
  inherited CreateDialog(Channel.Name + ' Properties', DialogWidth, DialogHeight, AOwner);
  FChannel := Channel;
  FClient := Client;
  AddRow('Channel:', Channel.Name, 16);
  AddRow('Records:', GroupedNumber(Channel.RecordCount), 40);
  AddRow('Size now:', Format('%.1f MiB', [Channel.Bytes / MebiByte]), 64);
  SizeLabel := TLabel.Create(Root);
  SizeLabel.Text := '&Largest size (MiB):';
  SizeLabel.SetBounds(16, 100, 150, 20);
  FSizeBox := TEditBox.Create(Root);
  FSizeBox.SetBounds(170, 96, 100, 24);
  FSizeBox.Text := IntToStr((Channel.MaximumBytes + MebiByte - 1) div MebiByte);
  FSizeBox.Hint := 'The oldest records go when the channel would be larger';
  DaysLabel := TLabel.Create(Root);
  DaysLabel.Text := '&Keep records (days):';
  DaysLabel.SetBounds(16, 134, 150, 20);
  FDaysBox := TEditBox.Create(Root);
  FDaysBox.SetBounds(170, 130, 100, 24);
  FDaysBox.Text := IntToStr(Channel.RetentionDays);
  FDaysBox.Hint := '0 keeps records as long as there is room';
  Note := TLabel.Create(Root);
  Note.Text := 'Only administrators may change these.';
  Note.SetBounds(16, 166, DialogWidth - 32, 20);
  Ok := AddButton('OK', ResultNone, DialogWidth - 184, DialogHeight - 36, 80, 26, True, False);
  Ok.OnClick := @OkClicked;
  AddButton('Cancel', ResultCancel, DialogWidth - 96, DialogHeight - 36, 80, 26, False, True);
end;

procedure TPropertiesDialog.OkClicked(Sender: TControl);
var
  Size: Int64;
  Days: Int64;
  Error: LongInt;
begin
  if not TryStrToInt64(Trim(FSizeBox.Text), Size) or (Size < 1) or (Size > 4096) then
  begin
    ShowMessageBox('Channel Properties', 'The largest size is a number of MiB from 1 to 4096.', MessageOk,
      SignWarning, Self);
    Exit;
  end;
  if not TryStrToInt64(Trim(FDaysBox.Text), Days) or (Days < 0) or (Days > 36500) then
  begin
    ShowMessageBox('Channel Properties', 'The days are a number from 0 to 36500.', MessageOk, SignWarning, Self);
    Exit;
  end;
  Error := FClient.SetChannelLimits(FChannel.Name, QWord(Size) * MebiByte, Days);
  if Error = ErrorNotPermitted then
  begin
    ShowMessageBox('Channel Properties', 'Only administrators may change how much a channel keeps.', MessageOk,
      SignError, Self);
    Exit;
  end;
  if Error <> ErrorNone then
  begin
    ShowMessageBox('Channel Properties', 'The log service did not take the change.', MessageOk, SignError, Self);
    Exit;
  end;
  FKept := True;
  EndModal(ResultOk);
end;

function ShowChannelProperties(const Channel: TLogChannelInfo; Client: TLogClient; Owner: TWindow): Boolean;
var
  Dialog: TPropertiesDialog;
begin
  Dialog := TPropertiesDialog.CreateFor(Channel, Client, Owner);
  try
    Dialog.ShowModal;
    Result := Dialog.Kept;
  finally
    Dialog.Free;
  end;
end;

end.
