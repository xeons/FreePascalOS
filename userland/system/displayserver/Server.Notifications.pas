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
  Notification icons: small pictures with a tooltip that programs put in
  the shell's notification area (a volume control, the network).

  The server only keeps them and passes them on: each icon is known to
  its program by a number it picked, and to the shell by one the server
  gives (programs' numbers may clash). They are kept while no shell runs,
  so a shell that starts later still shows them, and they go when their
  program ends. What an icon shows is one of the pictures the shell
  draws (NotificationPicture*): programs send no pixels. The shell hears
  each icon's program (its process) and the program's own number for
  it, so it can keep the user's choices about an icon; a click on an
  icon the shell does not handle itself is told to its program
  (RequestClickNotificationIcon, EventNotificationIconClicked).

  Notifications are messages a program shows in a pop-up by the
  notification area (RequestShowNotification): a picture, a title and
  a text, which travel in a section. The server numbers them, passes
  them to the shell (EventNotificationShown) and tells the program
  what became of each (clicked, or gone: EventNotificationAnswered,
  from RequestAnswerNotification) if it still runs. Without a shell
  they are dropped.
}
unit Server.Notifications;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Server.Clients;

{ Shows (Show) or takes away the icon Client numbers Code, with Picture
  and Tooltip. }
procedure SetNotificationIcon(Client: TClient; Code: LongWord; Show: Boolean; Picture: LongWord;
  const Tooltip: string);
{ The same with the program's own picture (NotificationPictureCustom):
  Length bytes of DataFormatBgra in Section, closed here. }
procedure SetNotificationIconWithPicture(Client: TClient; Code: LongWord; const Tooltip: string; Section: Int64;
  Length: LongInt);
{ RequestDescribeNotificationIcon from the shell: icon Number's picture. }
procedure DescribeNotificationIcon(Client: TClient; Number: LongWord);
{ Client is going: so are its icons. }
procedure ForgetClientNotificationIcons(Client: TClient);
{ Tells the shell (just registered) about every icon there is. }
procedure TellShellAllNotificationIcons;
{ Carries out RequestShowNotification (Handle: its section, closed
  here), RequestAnswerNotification and RequestClickNotificationIcon;
  False if Message is none of them. }
function CarryOutNotificationRequest(Client: TClient; const Message: TWindowMessage; Handle: Int64): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Drawing.Surfaces,
  Server.PictureSections,
  Server.Shell;

const
  MaximumIcons = 64;
  { Notifications the server remembers the programs of (the oldest go
    first: the shell answers long before). }
  MaximumPendingNotifications = 64;

type
  TNotificationIcon = record
    { The server's number for it, which the shell knows it by. }
    Number: LongWord;
    Client: TClient;
    { The program's number for it. }
    Code: LongWord;
    Picture: LongWord;
    Tooltip: string;
    { Its own picture (NotificationPictureCustom), and a number that
      changes with it (told to the shell in Left). }
    Image: TSurface;
    ImageVersion: LongWord;
  end;

  TPendingNotification = record
    { The server's number for it, the program's, and the program. }
    Number: LongWord;
    Code: LongWord;
    Client: TClient;
  end;

var
  Icons: array of TNotificationIcon;
  NextNumber: LongWord = 1;
  Pending: array of TPendingNotification;
  NextNotificationNumber: LongWord = 1;

function IndexOfIcon(Client: TClient; Code: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Icons) do
    if (Icons[Index].Client = Client) and (Icons[Index].Code = Code) then
      Exit(Index);
  Result := -1;
end;

procedure TellShell(const Icon: TNotificationIcon; Shown: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventNotificationIconChanged, 0);
  Message.Code := Icon.Number;
  Message.Value := Ord(Shown);
  Message.Flags := Icon.Picture;
  Message.Width := LongInt(Icon.Client.ProcessId);
  Message.Height := LongInt(Icon.Code);
  Message.Left := LongInt(Icon.ImageVersion);
  SetMessageText(Message, Icon.Tooltip);
  SendToShell(Message);
end;

{ The last icon takes its place, as it always has. }
procedure RemoveIcon(Index: LongInt);
begin
  TellShell(Icons[Index], False);
  FreeSurface(Icons[Index].Image);
  Icons[Index] := Icons[High(Icons)];
  SetLength(Icons, Length(Icons) - 1);
end;

procedure SetNotificationIcon(Client: TClient; Code: LongWord; Show: Boolean; Picture: LongWord;
  const Tooltip: string);
var
  Index: LongInt;
begin
  Index := IndexOfIcon(Client, Code);
  if not Show then
  begin
    if Index >= 0 then
      RemoveIcon(Index);
    Exit;
  end;
  if Index < 0 then
  begin
    if Length(Icons) = MaximumIcons then
      Exit;
    Index := Length(Icons);
    SetLength(Icons, Index + 1);
    Icons[Index].Number := NextNumber;
    Inc(NextNumber);
    Icons[Index].Client := Client;
    Icons[Index].Code := Code;
  end;
  Icons[Index].Picture := Picture;
  { Cut short to fit a message's text, as the shell will hear it. }
  Icons[Index].Tooltip := Copy(Tooltip, 1, TitleCapacity - 1);
  TellShell(Icons[Index], True);
end;

var
  ImageVersions: LongWord;

procedure SetNotificationIconWithPicture(Client: TClient; Code: LongWord; const Tooltip: string; Section: Int64;
  Length: LongInt);
var
  Data: TBytes;
  Picture: TSurface;
  Index: LongInt;
begin
  if not ReadSectionBytes(Section, Length, 8 + MaximumNotificationPictureSide * MaximumNotificationPictureSide * 4,
     Data) or not PictureFromBytes(Data, MaximumNotificationPictureSide, Picture) then
    Exit;
  SetNotificationIcon(Client, Code, True, NotificationPictureCustom, Tooltip);
  Index := IndexOfIcon(Client, Code);
  if Index < 0 then
  begin
    FreeSurface(Picture);
    Exit;
  end;
  FreeSurface(Icons[Index].Image);
  Icons[Index].Image := Picture;
  Inc(ImageVersions);
  Icons[Index].ImageVersion := ImageVersions;
  TellShell(Icons[Index], True);
end;

procedure DescribeNotificationIcon(Client: TClient; Number: LongWord);
var
  Message: TWindowMessage;
  Index: LongInt;
  Section: Int64;
begin
  Message := NewMessage(EventNotificationIconDescribed, 0);
  Section := -1;
  for Index := 0 to High(Icons) do
    if (Icons[Index].Number = Number) and (Icons[Index].Image.Pixels <> nil) then
    begin
      Section := SectionOfPixels(Icons[Index].Image);
      if Section >= 0 then
      begin
        Message.Code := Number;
        Message.Width := Icons[Index].Image.Width;
        Message.Height := Icons[Index].Image.Height;
      end;
      Break;
    end;
  if Section >= 0 then
  begin
    SendMessage(Client.Channel, @Message, SizeOf(Message), [Section]);
    CloseHandle(Section);
  end
  else
    SendToClient(Client, Message);
end;

procedure ForgetClientNotificationIcons(Client: TClient);
var
  Index: LongInt;
begin
  for Index := High(Icons) downto 0 do
    if Icons[Index].Client = Client then
      RemoveIcon(Index);
  { Their answers have nobody to go to. }
  for Index := High(Pending) downto 0 do
    if Pending[Index].Client = Client then
      Delete(Pending, Index, 1);
end;

{ The bytes of a notification's section (at most
  MaximumNotificationBytes). }
function SectionText(Handle: Int64; Length: LongInt): string;
var
  Bytes: Pointer;
begin
  Result := '';
  if (Handle < 0) or (Length <= 0) then
    Exit;
  if Length > MaximumNotificationBytes then
    Length := MaximumNotificationBytes;
  Bytes := MapSection(Handle, 0, QWord(Length));
  if Bytes = nil then
    Exit;
  SetLength(Result, Length);
  Move(Bytes^, Result[1], Length);
  UnmapSection(Bytes);
end;

{ The server's number of Client's icon Code (0: none). }
function IconNumber(Client: TClient; Code: LongWord): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  if Code = 0 then
    Exit;
  Index := IndexOfIcon(Client, Code);
  if Index >= 0 then
    Result := Icons[Index].Number;
end;

procedure ShowNotification(Client: TClient; const Message: TWindowMessage; Handle: Int64);
var
  Text: string;
  Shown: TWindowMessage;
  Section: Int64;
  Bytes: Pointer;
begin
  Text := SectionText(Handle, Message.Width);
  if not ShellRuns or (Text = '') then
    Exit;
  Section := CreateSection(QWord(Length(Text)));
  if Section < 0 then
    Exit;
  Bytes := MapSection(Section, 0, QWord(Length(Text)));
  if Bytes = nil then
  begin
    CloseHandle(Section);
    Exit;
  end;
  Move(Text[1], Bytes^, Length(Text));
  UnmapSection(Bytes);
  if Length(Pending) = MaximumPendingNotifications then
    Delete(Pending, 0, 1);
  SetLength(Pending, Length(Pending) + 1);
  Pending[High(Pending)].Number := NextNotificationNumber;
  Pending[High(Pending)].Code := Message.Code;
  Pending[High(Pending)].Client := Client;
  Shown := NewMessage(EventNotificationShown, 0);
  Shown.Value := LongInt(NextNotificationNumber);
  Shown.Code := IconNumber(Client, LongWord(Message.Value));
  Shown.Flags := Message.Flags;
  Shown.Width := Length(Text);
  Shown.Height := LongInt(Client.ProcessId);
  Inc(NextNotificationNumber);
  SendToShellWithHandle(Shown, Section);
  CloseHandle(Section);
end;

procedure AnswerNotification(Number, Answer: LongWord);
var
  Index: LongInt;
  Message: TWindowMessage;
begin
  for Index := 0 to High(Pending) do
    if Pending[Index].Number = Number then
    begin
      Message := NewMessage(EventNotificationAnswered, 0);
      Message.Code := Answer;
      Message.Value := LongInt(Pending[Index].Code);
      SendToClient(Pending[Index].Client, Message);
      Delete(Pending, Index, 1);
      Exit;
    end;
end;

procedure ClickIcon(Number: LongWord; Button: LongInt);
var
  Index: LongInt;
  Message: TWindowMessage;
begin
  for Index := 0 to High(Icons) do
    if Icons[Index].Number = Number then
    begin
      Message := NewMessage(EventNotificationIconClicked, 0);
      Message.Code := Icons[Index].Code;
      Message.Value := Button;
      SendToClient(Icons[Index].Client, Message);
      Exit;
    end;
end;

function CarryOutNotificationRequest(Client: TClient; const Message: TWindowMessage; Handle: Int64): Boolean;
begin
  Result := True;
  case Message.Kind of
    RequestShowNotification:
      ShowNotification(Client, Message, Handle);
    RequestAnswerNotification:
      if IsShell(Client) then
        AnswerNotification(LongWord(Message.Value), Message.Code);
    RequestClickNotificationIcon:
      if IsShell(Client) then
        ClickIcon(Message.Code, Message.Value);
  else
    Result := False;
  end;
  if Result and (Handle >= 0) then
    CloseHandle(Handle);
end;

procedure TellShellAllNotificationIcons;
var
  Index: LongInt;
begin
  for Index := 0 to High(Icons) do
    TellShell(Icons[Index], True);
end;

end.
