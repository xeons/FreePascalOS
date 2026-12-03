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
  Icons in the shell's notification area, for any program: a small
  picture (one the shell draws: NotificationPicture* in
  Windowing.Protocol) with a tooltip. A program numbers its icons as it
  likes; showing one again with the same number changes it. They go
  when the program ends. The display server keeps them for the shell,
  so they may be shown before a shell runs. A click on one the shell
  does not answer itself reaches the program (OnNotificationIconClicked).

  A notification is a message in a pop-up by the notification area
  (ShowNotification: a picture, a title and a text, "Download complete:
  report.pdf"), which goes by itself after a while; the program hears
  whether the user clicked it or it went (OnNotificationAnswered), and
  may bring its window forward when clicked. Without a shell nothing
  shows.
}
unit Windowing.Notifications;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Windowing.WindowIcons;

{ Shows (or changes) this program's icon Number: Picture with Tooltip.
  The program must be connected (ConnectToDisplay). }
procedure ShowNotificationIcon(Number: LongWord; Picture: LongWord; const Tooltip: string);
procedure RemoveNotificationIcon(Number: LongWord);
{ The same with the program's own picture (at most
  MaximumNotificationPictureSide across; NotificationPictureCustom).
  False if it is too large or empty. }
function ShowNotificationIconPicture(Number: LongWord; const Picture: TIconPicture; const Tooltip: string): Boolean;
{ For the shell: the picture of the icon the server numbers Number
  (one that showed NotificationPictureCustom); False if none. }
function DescribeNotificationIconPicture(Number: LongWord; out Picture: TIconPicture): Boolean;

type
  { Code: the program's number for the notification (ShowNotification);
    Answer: NotificationAnswerClicked or NotificationAnswerDismissed. }
  TNotificationAnsweredEvent = procedure(Code: LongWord; Answer: LongWord) of object;
  { Number: the program's number for the icon; Button: the button. }
  TNotificationIconClickedEvent = procedure(Number: LongWord; Button: LongWord) of object;

var
  OnNotificationAnswered: TNotificationAnsweredEvent;
  OnNotificationIconClicked: TNotificationIconClickedEvent;

{ Shows a notification: Picture (NotificationPicture*), Title and Text
  (UTF-8; together at most MaximumNotificationBytes); Code is the
  program's number for it (OnNotificationAnswered gives it back), and
  IconNumber the program's notification icon it comes from (0: none).
  False if it could not be sent. }
function ShowNotification(Code: LongWord; Picture: LongWord; const Title, Text: string;
  IconNumber: LongWord = 0): Boolean;
{ Whether an event of Kind is about notifications (the message loop
  hands those to DeliverNotificationEvent). }
function IsNotificationEvent(Kind: LongWord): Boolean;
procedure DeliverNotificationEvent(const Message: TWindowMessage);

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Windowing.Connection,
  Windowing.SectionRequests;

function ShowNotificationIconPicture(Number: LongWord; const Picture: TIconPicture; const Tooltip: string): Boolean;
var
  Message: TWindowMessage;
begin
  Result := False;
  if (Picture.Width > MaximumNotificationPictureSide) or (Picture.Height > MaximumNotificationPictureSide) then
    Exit;
  Message := NewMessage(RequestSetNotificationIcon, 0);
  Message.Code := Number;
  Message.Value := 1;
  Message.Flags := NotificationPictureCustom;
  SetMessageText(Message, Tooltip);
  Result := SendRequestWithBytes(Message, EncodeBgraPicture(Picture));
end;

function DescribeNotificationIconPicture(Number: LongWord; out Picture: TIconPicture): Boolean;
var
  Message: TWindowMessage;
  Section: Int64;
begin
  Picture.Width := 0;
  Picture.Height := 0;
  Picture.Pixels := nil;
  Result := False;
  if not IsConnected then
    Exit;
  Message := NewMessage(RequestDescribeNotificationIcon, 0);
  Message.Code := Number;
  SendRequest(Message, -1);
  if not WaitForEvent(EventNotificationIconDescribed, 5000, Message) then
    Exit;
  Section := TakeMessageHandle(Message);
  if Message.Code = 0 then
  begin
    if Section >= 0 then
      CloseHandle(Section);
    Exit;
  end;
  Picture := ReadPictureSection(Section, Message.Width, Message.Height);
  Result := Picture.Width > 0;
end;

procedure ShowNotificationIcon(Number: LongWord; Picture: LongWord; const Tooltip: string);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetNotificationIcon, 0);
  Message.Code := Number;
  Message.Value := 1;
  Message.Flags := Picture;
  SetMessageText(Message, Tooltip);
  SendRequest(Message, -1);
end;

procedure RemoveNotificationIcon(Number: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetNotificationIcon, 0);
  Message.Code := Number;
  SendRequest(Message, -1);
end;

function ShowNotification(Code: LongWord; Picture: LongWord; const Title, Text: string;
  IconNumber: LongWord): Boolean;
var
  Message: TWindowMessage;
  Content: string;
  Section: Int64;
  Bytes: Pointer;
begin
  Result := False;
  if not IsConnected then
    Exit;
  Content := Copy(Title + #10 + Text, 1, MaximumNotificationBytes);
  Section := CreateSection(QWord(Length(Content)));
  if Section < 0 then
    Exit;
  Bytes := MapSection(Section, 0, QWord(Length(Content)));
  if Bytes = nil then
  begin
    CloseHandle(Section);
    Exit;
  end;
  Move(Content[1], Bytes^, Length(Content));
  UnmapSection(Bytes);
  Message := NewMessage(RequestShowNotification, 0);
  Message.Code := Code;
  Message.Value := LongInt(IconNumber);
  Message.Flags := Picture;
  Message.Width := Length(Content);
  SendRequest(Message, Section);
  CloseHandle(Section);
  Result := True;
end;

function IsNotificationEvent(Kind: LongWord): Boolean;
begin
  Result := (Kind = EventNotificationAnswered) or (Kind = EventNotificationIconClicked);
end;

procedure DeliverNotificationEvent(const Message: TWindowMessage);
begin
  case Message.Kind of
    EventNotificationAnswered:
      if Assigned(OnNotificationAnswered) then
        OnNotificationAnswered(LongWord(Message.Value), Message.Code);
    EventNotificationIconClicked:
      if Assigned(OnNotificationIconClicked) then
        OnNotificationIconClicked(Message.Code, LongWord(Message.Value));
  end;
end;

end.
