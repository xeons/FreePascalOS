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
  The Bluetooth notification icon: shown while the computer has a
  Bluetooth adapter, the rune crossed out when Bluetooth is off, plain
  when on, with dots when a device is connected (the tooltip names the
  devices). Looked at every second (Refresh, from the taskbar's clock);
  a click opens the list of devices (Desktop.BluetoothPopup).

  It also asks pairing's questions (SystemPanels.BluetoothPairing) that
  are its own: those of a pairing the taskbar's list started, and those
  of a device that began pairing by itself (a phone, say); a pairing
  the Control Panel started asks there. How a pairing started here
  ended is told in a balloon.
}
unit Desktop.BluetoothIndicator;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TBluetoothIndicator = class
  private
    FShown: Boolean;
    FShownTooltip: string;
    FShownPicture: LongWord;
    FAsking: Boolean;
  public
    procedure Refresh;
  end;

function IsBluetoothPicture(Picture: LongWord): Boolean;
{ A pairing the taskbar started (Desktop.BluetoothPopup): its end is
  told in a balloon. }
procedure FollowBluetoothPairing(const Address: TAbiBluetoothAddress; const Name: string; Serial: LongWord);

implementation

uses
  SysUtils,
  Sys.Errors,
  Sys.Processes,
  Sys.BluetoothService,
  Windowing.Protocol,
  Windowing.Notifications,
  SystemPanels.BluetoothPairing,
  Desktop.Report;

const
  BluetoothIconNumber = 5;
  PairingNotificationCode = 41;

var
  Following: Boolean;
  FollowedAddress: TAbiBluetoothAddress;
  FollowedName: string;
  FollowedSerial: LongWord;

function IsBluetoothPicture(Picture: LongWord): Boolean;
begin
  Result := (Picture >= NotificationPictureBluetoothOff) and (Picture <= NotificationPictureBluetoothConnected);
end;

procedure FollowBluetoothPairing(const Address: TAbiBluetoothAddress; const Name: string; Serial: LongWord);
begin
  Following := True;
  FollowedAddress := Address;
  FollowedName := Name;
  FollowedSerial := Serial;
end;

procedure TBluetoothIndicator.Refresh;
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Tooltip, Connected: string;
  Picture: LongWord;
  Index: Integer;
  Question: TBluetoothQuestion;
begin
  if FAsking then
    Exit;
  Request := NewBluetoothRequest(BluetoothRequestStatus);
  if (AskBluetoothService(Request, Reply) <> ErrorNone) or (Reply.State.Present = 0) then
  begin
    if FShown then
      RemoveNotificationIcon(BluetoothIconNumber);
    FShown := False;
    Exit;
  end;
  Connected := '';
  for Index := 0 to Integer(Reply.DeviceCount) - 1 do
    if (Reply.Devices[Index].Flags and BluetoothDeviceConnected) <> 0 then
    begin
      if Connected <> '' then
        Connected := Connected + ', ';
      Connected := Connected + BluetoothDeviceName(Reply.Devices[Index]);
    end;
  if (Reply.State.Setup <> BluetoothSetupReady) or (Reply.State.Powered = 0) then
  begin
    Picture := NotificationPictureBluetoothOff;
    if Reply.State.Setup = BluetoothSetupReady then
      Tooltip := 'Bluetooth is off'
    else
      Tooltip := 'Bluetooth: ' + BluetoothStateText(Reply.State);
  end
  else if Connected <> '' then
  begin
    Picture := NotificationPictureBluetoothConnected;
    Tooltip := 'Bluetooth: ' + Connected;
  end
  else
  begin
    Picture := NotificationPictureBluetoothOn;
    Tooltip := 'Bluetooth: no device connected';
  end;
  if not FShown or (Tooltip <> FShownTooltip) or (Picture <> FShownPicture) then
  begin
    FShown := True;
    FShownTooltip := Tooltip;
    FShownPicture := Picture;
    ShowNotificationIcon(BluetoothIconNumber, Picture, Tooltip);
  end;
  { A question for the taskbar: the device began, or the pairing was
    started from the taskbar's list. }
  Question := Reply.Question;
  if (Question.Kind <> 0) and ((Question.AskedBy = 0) or (Question.AskedBy = QWord(CurrentProcessId))) then
  begin
    FAsking := True;
    try
      AnswerBluetoothQuestion(nil, Question);
    finally
      FAsking := False;
    end;
  end;
  if Following and (Reply.PairingSerial <> FollowedSerial) and SameAddress(Reply.PairingAddress, FollowedAddress) then
  begin
    Following := False;
    if Reply.PairingStatus = 0 then
      ShowNotification(PairingNotificationCode, NotificationPictureBluetoothConnected, 'Bluetooth',
        FollowedName + ' is paired.', BluetoothIconNumber)
    else
      ShowNotification(PairingNotificationCode, NotificationPictureWarning, 'Could not pair with ' + FollowedName,
        BluetoothStatusText(Reply.PairingStatus), BluetoothIconNumber);
    Say('bluetooth-paired ' + IntToStr(Reply.PairingStatus));
  end;
end;

end.
