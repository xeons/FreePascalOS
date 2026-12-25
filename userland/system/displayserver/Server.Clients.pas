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
  The programs connected to the server, and what they ask of it.

  Each is a channel accepted at the port. ServeClient takes every
  message waiting on its channel and carries it out; when the channel
  breaks (the program ended) its windows go. Events for a program are
  sent without waiting: if its queue is full (it stopped reading) they
  are dropped rather than holding up everyone else.

  Besides their windows, programs ask about the displays (each one's
  place, size, scale, modes and work area) and change a display's scale
  or mode; places they give and are told are logical units of the
  desktop (Server.Desktop). One of them may be the shell
  (Server.Shell), which alone sets work areas and takes keys for the
  whole desktop (Server.Hotkeys); any program may put icons in its
  notification area (Server.Notifications) and list the other programs'
  windows (Server.WindowList). Who each program is - its process and
  the user it runs as - is asked of the kernel when it connects, and
  decides whose windows it may see and manage.
}
unit Server.Clients;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol;

const
  { Wait handles: the input device and the port take two of 64. }
  MaximumClients = 62;
  { The requests a client's turn carries out at most: one that sends
    faster than the server carries them out must not keep it from the
    other clients, the input and the screen. }
  MessagesPerTurn = 256;

type
  { A connected program. }
  TClient = class
  public
    Channel: Int64;
    { The program at the other end, and its effective user when it
      connected. }
    ProcessId: QWord;
    UserId: LongWord;
    { Whether it answers pings (Server.Responsiveness), the one it was
      sent last, when, whether it is still unanswered, and whether the
      program has stopped responding. }
    AnswersPings: Boolean;
    PingNumber: LongInt;
    PingSentAt: QWord;
    PingOutstanding: Boolean;
    NotResponding: Boolean;
    { The last EventSurfaceReleased its full queue refused, sent again
      soon (Server.SurfaceReleases); 0: none. }
    UnsentSurfaceRelease: LongWord;
    UnsentSurfaceWindow: LongWord;
    constructor Create(ClientChannel: Int64; ClientProcessId: QWord; ClientUserId: LongWord);
  end;

var
  { Every connected program. }
  Clients: array of TClient;

function ClientCount: LongInt;
{ The client at the other end of Channel; nil if none is. }
function ClientWithChannel(Channel: Int64): TClient;

procedure AcceptClients(Port: Int64);
{ Carries out what the client sent: at most MessagesPerTurn requests,
  the rest on its next turn. }
procedure ServeClient(Client: TClient);
procedure SendToClient(Client: TClient; var Message: TWindowMessage);

implementation

uses
  Windowing.Theme,
  Abi.SystemCalls,
  Sys.Objects,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Sys.Display,
  Server.Screen,
  Server.Desktop,
  Server.Windows,
  Server.Composer,
  Server.PresentChecks,
  Server.SurfaceReleases,
  Server.Actions,
  Server.Input,
  Server.Scale,
  Server.Modes,
  Server.MouseSettings,
  Server.KeyboardSettings,
  Server.Touchpad,
  Windowing.TouchpadOptions,
  Sys.Keyboard,
  Windowing.KeyboardSettings,
  Server.RememberedSettings,
  Server.PointerAreas,
  Server.WorkAreas,
  Server.WindowStates,
  Server.Shell,
  Server.Hotkeys,
  Server.WindowList,
  Server.Notifications,
  Server.DataOffers,
  Server.WindowIcons,
  Server.ScreenLock,
  Server.Responsiveness,
  Server.VirtualDesktops,
  Server.TaskbarStates,
  Server.Thumbnails,
  Server.WindowSettings,
  Server.DataFormats,
  Server.CustomPointers,
  Server.Peek,
  Server.SurfaceScaling,
  Server.AutoRotation;

constructor TClient.Create(ClientChannel: Int64; ClientProcessId: QWord; ClientUserId: LongWord);
begin
  inherited Create;
  Channel := ClientChannel;
  ProcessId := ClientProcessId;
  UserId := ClientUserId;
end;

function ClientCount: LongInt;
begin
  Result := Length(Clients);
end;

function ClientWithChannel(Channel: Int64): TClient;
var
  Index: LongInt;
begin
  for Index := 0 to High(Clients) do
    if Clients[Index].Channel = Channel then
      Exit(Clients[Index]);
  Result := nil;
end;

procedure SendToClient(Client: TClient; var Message: TWindowMessage);
begin
  if Client <> nil then
    SendMessage(Client.Channel, @Message, SizeOf(Message), []);
end;

procedure AcceptClients(Port: Int64);
var
  Channel: Int64;
  Peer: TAbiChannelPeer;
begin
  repeat
    Channel := AcceptConnection(Port);
    if Channel < 0 then
      Exit;
    if ClientCount = MaximumClients then
    begin
      CloseHandle(Channel);
      Continue;
    end;
    { A program the kernel cannot name is let in as nobody in particular:
      it sees and manages only its own windows. }
    if GetChannelPeer(Channel, Peer) <> ErrorNone then
    begin
      Peer.ProcessId := 0;
      Peer.UserId := High(LongWord);
    end;
    Insert(TClient.Create(Channel, Peer.ProcessId, Peer.UserId), Clients, Length(Clients));
  until False;
end;

procedure DisconnectClient(Client: TClient);
var
  Index: LongInt;
begin
  for Index := WindowCount - 1 downto 0 do
    if (Index < WindowCount) and (Windows[Index].Client = Client) then
      DestroyWindow(Windows[Index]);
  ForgetClientNotificationIcons(Client);
  ForgetClientPointers(Client);
  ForgetClientData(Client);
  if IsShell(Client) then
    ForgetHotkeys;
  ForgetClientInShell(Client);
  ForgetClientInLock(Client);
  CloseHandle(Client.Channel);
  { The last client takes its place, as it always has. }
  for Index := 0 to High(Clients) do
    if Clients[Index] = Client then
    begin
      Clients[Index] := Clients[High(Clients)];
      SetLength(Clients, Length(Clients) - 1);
      Break;
    end;
  Client.Free;
end;

{ Maps Section as the window's surface (Width x Height pixels), or its
  pair of surfaces one after the other (Pairing: SurfaceBufferPair), the
  first shown. }
function TakeSurface(Window: TServerWindow; Section: Int64; Width, Height, Pairing: LongInt): Boolean;
var
  Pixels: Pointer;
  BufferBytes: QWord;
  Count: LongInt;
begin
  Result := False;
  if (Width <= 0) or (Height <= 0) or (Width > 16384) or (Height > 16384) then
    Exit;
  if Pairing = SurfaceBufferPair then
    Count := 2
  else
    Count := 1;
  BufferBytes := QWord(Width) * QWord(Height) * 4;
  Pixels := MapSection(Section, 0, BufferBytes * QWord(Count));
  if Pixels = nil then
    Exit;
  ReleaseSurface(Window);
  Window.Section := Section;
  Window.SurfaceMapping := Pixels;
  Window.SurfaceBufferCount := Count;
  Window.SurfaceBuffers[0] := SurfaceOnPixels(Pixels, Width, Height, Width * 4);
  if Count = 2 then
    Window.SurfaceBuffers[1] := SurfaceOnPixels(PByte(Pixels) + BufferBytes, Width, Height, Width * 4);
  Window.Surface := Window.SurfaceBuffers[0];
  SetLength(Window.ShownPictureCopy, 0);
  if Count = 2 then
    NoteSurfaceShown(Window);
  Result := True;
end;

{ RequestDamage naming a surface of the window's pair: that one is shown
  from now on, and the program hears that the other is no longer read. }
procedure ShowSurfaceOfPair(Client: TClient; Window: TServerWindow; const Message: TWindowMessage);
begin
  if (Window.SurfaceBufferCount <> 2) or (Message.Value < 0) or (Message.Value > 1) then
    Exit;
  CheckShownSurfaceKept(Window);
  Window.Surface := Window.SurfaceBuffers[Message.Value];
  NoteSurfaceShown(Window);
  SendSurfaceRelease(Client, Window.Id, Message.Code);
end;

{ Window number Id, if it is this client's. }
function OwnWindowNumbered(Client: TClient; Id: LongWord): TServerWindow;
begin
  Result := FindWindow(Id);
  if (Result <> nil) and (Result.Client <> Client) then
    Result := nil;
end;

{ The window Message names, if it is this client's. }
function OwnWindow(Client: TClient; const Message: TWindowMessage): TServerWindow;
begin
  Result := OwnWindowNumbered(Client, Message.Window);
end;

procedure CreateWindowFor(Client: TClient; var Message: TWindowMessage; Section: Int64);
var
  Window: TServerWindow;
  OwnerWindow: TServerWindow;
  Reply: TWindowMessage;
begin
  { Only a window of the same program can own it. }
  OwnerWindow := OwnWindowNumbered(Client, Message.Code);
  Window := AddWindow(Client, Message.Flags, OwnerWindow);
  if Window = nil then
  begin
    CloseHandle(Section);
    Exit;
  end;
  if not TakeSurface(Window, Section, Message.SurfaceWidth, Message.SurfaceHeight, Message.Value) then
  begin
    CloseHandle(Section);
    RemoveWindow(Window);
    Exit;
  end;
  LogicalToDesktop(Message.Left, Message.Top, Window.ClientLeft, Window.ClientTop);
  Window.Title := MessageText(Message);
  PutOnCurrentDesktop(Window);
  Reply := NewMessage(EventWindowCreated, Window.Id);
  SendToClient(Client, Reply);
  { The program drew it at display 0's scale (what it was welcomed with);
    on another display it is told that one's. Then it is kept out of the
    shell's taskbar. }
  Window.ScreenNumber := 0;
  SettleWindowOnScreen(Window);
  PlaceWindowInWorkArea(Window);
  SettleWindowOnScreen(Window);
end;

procedure DescribeScreen(Client: TClient; Number: LongInt);
var
  Reply: TWindowMessage;
  Screen: PScreen;
begin
  Reply := NewMessage(EventDisplayDescribed, 0);
  Screen := ScreenByNumber(Number);
  if Screen <> nil then
  begin
    Reply.Flags := DisplayExists or (LongWord(Ord(Screen^.Rotation)) shl 4);
    if Number = 0 then
    begin
      if CanAutoRotate then
        Reply.Flags := Reply.Flags or DisplayCanRotate;
      if RotationLocked then
        Reply.Flags := Reply.Flags or DisplayRotationLocked;
    end;
    Reply.Width := ScreenWidth(Screen);
    Reply.Height := ScreenHeight(Screen);
    Reply.Value := Screen^.Dpi;
    Reply.Code := Screen^.ScalePercent;
    Reply.Left := Screen^.LogicalBounds.Left;
    Reply.Top := Screen^.LogicalBounds.Top;
    Reply.SurfaceWidth := RectangleWidth(Screen^.LogicalBounds);
    Reply.SurfaceHeight := RectangleHeight(Screen^.LogicalBounds);
  end;
  SendToClient(Client, Reply);
end;

procedure DescribeScreenMode(Client: TClient; Number, Index: LongInt);
var
  Reply: TWindowMessage;
  Screen: PScreen;
  Width: LongWord;
  Height: LongWord;
begin
  Reply := NewMessage(EventDisplayMode, 0);
  Screen := ScreenByNumber(Number);
  if (Screen <> nil) and DisplayModeAt(Screen^.Device, Index, Width, Height) then
  begin
    Reply.Width := Width;
    Reply.Height := Height;
    if (Width = Screen^.Device.Width) and (Height = Screen^.Device.Height) then
      Reply.Flags := DisplayModeCurrent;
  end;
  SendToClient(Client, Reply);
end;

procedure DescribeWorkArea(Client: TClient; Number: LongInt);
var
  Reply: TWindowMessage;
  Screen: PScreen;
  Area: TRectangle;
begin
  Reply := NewMessage(EventWorkArea, 0);
  Reply.Code := LongWord(Number);
  Screen := ScreenByNumber(Number);
  if Screen <> nil then
  begin
    Area := LogicalWorkArea(Screen);
    Reply.Flags := DisplayExists;
    Reply.Left := Area.Left;
    Reply.Top := Area.Top;
    Reply.Width := RectangleWidth(Area);
    Reply.Height := RectangleHeight(Area);
  end;
  SendToClient(Client, Reply);
end;

procedure AnswerShellRegistration(Client: TClient);
var
  Reply: TWindowMessage;
begin
  Reply := NewMessage(EventShellRegistered, 0);
  Reply.Value := Ord(RegisterShell(Client));
  SendToClient(Client, Reply);
  { Its windows' list follows from the server's loop (Server.Shell);
    the icons there are already are told now. }
  if Reply.Value <> 0 then
  begin
    TellShellAllNotificationIcons;
    TellShellDesktops;
    TellShellAllTaskbarStates;
  end;
end;

procedure SendWelcome(Client: TClient);
var
  Reply: TWindowMessage;
begin
  Reply := NewMessage(EventWelcome, 0);
  Reply.Width := ScreenWidth(@Screens[0]);
  Reply.Height := ScreenHeight(@Screens[0]);
  Reply.Value := Screens[0].Dpi;
  Reply.Code := Screens[0].ScalePercent;
  SendToClient(Client, Reply);
end;

procedure SendMouseSettings(Client: TClient);
var
  Reply: TWindowMessage;
begin
  Reply := NewMessage(EventMouseSettings, 0);
  Reply.Code := MouseSpeed;
  Reply.Value := MouseAcceleration;
  if LeftHandedButtons then
    Reply.Flags := MouseLeftHanded;
  SendToClient(Client, Reply);
end;

procedure SendTouchpadSettings(Client: TClient);
var
  Reply: TWindowMessage;
begin
  Reply := NewMessage(EventTouchpadSettings, 0);
  PackTouchpadSettings(CurrentTouchpadSettings, @Reply.Text[0]);
  Reply.Value := TouchpadsSeen;
  Reply.Code := LongWord(ExternalPointerDevices);
  SendToClient(Client, Reply);
end;

procedure SendKeyboardSettings(Client: TClient);
var
  Reply: TWindowMessage;
  Settings: TKeyboardSettings;
begin
  Settings := CurrentKeyboardSettings;
  Reply := NewMessage(EventKeyboardSettings, 0);
  PutKeyboardSettings(Reply, Settings);
  SendToClient(Client, Reply);
end;

procedure TakeKeyboardSettings(const Message: TWindowMessage);
begin
  Server.KeyboardSettings.ChangeKeyboardSettings(KeyboardSettingsOfMessage(Message));
end;

{ The requests about no window in particular (Window 0): the greeting,
  the displays, the mouse's and keyboards' settings, the shell and
  notification icons;
  False if Message is not one. }
function CarryOutDisplayRequest(Client: TClient; var Message: TWindowMessage): Boolean;
var
  Screen: PScreen;
begin
  Result := True;
  case Message.Kind of
    RequestHello:
      begin
        Client.AnswersPings := (Message.Flags and HelloAnswersPings) <> 0;
        SendWelcome(Client);
      end;
    RequestAnswerPing:
      NoteAnswerToPing(Client, Message.Value);
    RequestSetScale:
      begin
        Screen := ScreenByNumber(Message.Value);
        if Screen <> nil then
        begin
          ChangeScale(Screen, Message.Code);
          if (Message.Flags and DisplayRemember) <> 0 then
            RememberScreenScale(Screen);
        end;
        DescribeScreen(Client, Message.Value);
      end;
    RequestDescribeDisplay:
      DescribeScreen(Client, LongInt(Message.Code));
    RequestSetRotationLock:
      begin
        SetRotationLock(Message.Value <> 0);
        if (Message.Flags and DisplayRemember) <> 0 then
          RememberRotationLock;
        DescribeScreen(Client, 0);
      end;
    RequestSetDisplayMode:
      begin
        Screen := ScreenByNumber(LongInt(Message.Code));
        if (Screen <> nil) and (ChangeMode(Screen, Message.Width, Message.Height) = ErrorNone) and
           ((Message.Flags and DisplayRemember) <> 0) then
          RememberScreenMode(Screen);
        DescribeScreen(Client, LongInt(Message.Code));
      end;
    RequestDescribeDisplayMode:
      DescribeScreenMode(Client, LongInt(Message.Code), Message.Value);
    RequestGetMouseSettings:
      SendMouseSettings(Client);
    RequestSetMouseSettings:
      begin
        ChangeMouseSettings(Message.Code, LongWord(Message.Value),
          (Message.Flags and MouseLeftHanded) <> 0);
        SendMouseSettings(Client);
      end;
    RequestGetTouchpadSettings:
      SendTouchpadSettings(Client);
    RequestSetTouchpadSettings:
      begin
        ApplyTouchpadSettings(UnpackTouchpadSettings(@Message.Text[0]));
        SendTouchpadSettings(Client);
      end;
    RequestGetKeyboardSettings:
      SendKeyboardSettings(Client);
    RequestSetKeyboardSettings:
      begin
        TakeKeyboardSettings(Message);
        SendKeyboardSettings(Client);
      end;
    RequestRegisterShell:
      AnswerShellRegistration(Client);
    RequestSetWorkArea:
      begin
        Screen := ScreenByNumber(LongInt(Message.Code));
        if (Screen <> nil) and IsShell(Client) then
          SetWorkArea(Screen, MakeRectangle(Message.Left, Message.Top, Message.Width, Message.Height));
      end;
    RequestDescribeWorkArea:
      DescribeWorkArea(Client, LongInt(Message.Code));
    RequestSetNotificationIcon:
      SetNotificationIcon(Client, Message.Code, Message.Value <> 0, Message.Flags, MessageText(Message));
    RequestListWindows:
      ListWindowsFor(Client);
    RequestRegisterHotkey:
      if IsShell(Client) then
        SetHotkey(Message.Code, Message.Modifiers, Message.Value <> 0, Message.Flags);
    RequestDesktops:
      CarryOutDesktopsRequest(Client, Message);
    RequestPeek:
      CarryOutPeekRequest(Client, Message);
  else
    Result := False;
  end;
end;

procedure CarryOut(Client: TClient; var Message: TWindowMessage; Handle: Int64);
var
  Window: TServerWindow;
  Changed: TRectangle;
  Left: LongInt;
  Top: LongInt;
begin
  { The clipboard and drags (Server.DataOffers): sections come with them. }
  if CarryOutDataRequest(Client, Message, Handle) then
    Exit;
  { The program's pictures and shapes: sections come with them. }
  case Message.Kind of
    RequestCreatePointerPicture:
      begin
        CreatePointerPicture(Client, Handle, Message.Width, Message.Left, Message.Top);
        Exit;
      end;
    RequestSetNotificationIcon:
      if (Message.Flags = NotificationPictureCustom) and (Message.Value <> 0) then
      begin
        SetNotificationIconWithPicture(Client, Message.Code, MessageText(Message), Handle, Message.Width);
        Exit;
      end;
    RequestSetWindowShape:
      begin
        Window := OwnWindow(Client, Message);
        if Window <> nil then
          SetWindowShape(Window, Message.Code, Handle, Message.Width)
        else if Handle >= 0 then
          CloseHandle(Handle);
        Exit;
      end;
  end;
  if (Message.Kind = RequestDestroyPointerPicture) or (Message.Kind = RequestSetPointerPosition) or
     (Message.Kind = RequestDescribeNotificationIcon) then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    case Message.Kind of
      RequestDestroyPointerPicture:
        DestroyPointerPicture(Client, Message.Code);
      RequestSetPointerPosition:
        SetPointerPositionFor(Client, Message.Left, Message.Top);
    else
      if IsShell(Client) then
        DescribeNotificationIcon(Client, Message.Code);
    end;
    Exit;
  end;
  if Message.Kind = RequestDescribePointer then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    DescribePointerTo(Client);
    Exit;
  end;
  if Message.Kind = RequestDescribeWindowAt then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    DescribeWindowAtTo(Client, Message.Left, Message.Top);
    Exit;
  end;
  if Message.Kind = RequestRegisterDataFormat then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    CarryOutFormatRequest(Client, MessageText(Message), Message.Code);
    Exit;
  end;
  { Window icons (Server.WindowIcons): pictures come in sections. }
  if CarryOutIconRequest(Client, Message, Handle) then
    Exit;
  if CarryOutDisplayRequest(Client, Message) or CarryOutLockRequest(Client, Message) then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    Exit;
  end;
  if Message.Kind = RequestCreateWindow then
  begin
    if Handle < 0 then
      Exit;
    CreateWindowFor(Client, Message, Handle);
    Exit;
  end;
  { Notifications: a section comes with RequestShowNotification. }
  if CarryOutNotificationRequest(Client, Message, Handle) then
    Exit;
  if Message.Kind = RequestManageWindow then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    Window := FindWindow(Message.Window);
    if (Window <> nil) and MayManageWindow(Client, Window) then
      ManageWindow(Window, Message);
    Exit;
  end;
  { About windows that may be another program's: its taskbar button
    (the shell presses a thumbnail button), its thumbnail. }
  if (Message.Kind = RequestDescribeWindowThumbnail) or (Message.Kind = RequestPressThumbnailButton) then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    Window := FindWindow(Message.Window);
    if Message.Kind = RequestDescribeWindowThumbnail then
      DescribeThumbnail(Client, Window, Message.Width, Message.Height)
    else if Window <> nil then
      CarryOutTaskbarRequest(Client, Window, Message);
    Exit;
  end;
  Window := OwnWindow(Client, Message);
  if Window = nil then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    Exit;
  end;
  if CarryOutTaskbarRequest(Client, Window, Message) then
  begin
    if Handle >= 0 then
      CloseHandle(Handle);
    Exit;
  end;
  case Message.Kind of
    RequestDestroyWindow:
      DestroyWindow(Window);
    RequestShowWindow:
      ShowWindow(Window, Message.Value <> 0);
    RequestMoveWindow:
      begin
        LogicalToDesktop(Message.Left, Message.Top, Left, Top);
        MoveWindowTo(Window, Left, Top);
        SettleWindowOnScreen(Window);
      end;
    RequestSetTitle:
      begin
        Window.Title := MessageText(Message);
        if Window.Visible then
          DamageWindow(Window);
      end;
    RequestSetSurface:
      if Handle >= 0 then
      begin
        if Window.Visible then
          DamageWindow(Window);
        if not TakeSurface(Window, Handle, Message.SurfaceWidth, Message.SurfaceHeight, Message.Value) then
          CloseHandle(Handle);
        if Window.Visible then
          DamageWindow(Window);
      end;
    RequestDamage:
      begin
        ShowSurfaceOfPair(Client, Window, Message);
        if Window.Visible and ShownPartOfSurface(Window, MakeRectangle(Message.Left, Message.Top, Message.Width,
          Message.Height), Changed) then
          AddDamage(Changed);
      end;
    RequestActivate:
      { A program does not switch the virtual desktop: its window
        asks for attention there instead. }
      if IsOnCurrentDesktop(Window) then
        ActivateWindow(Window)
      else
        AskForAttention(DesktopHolder(Window));
    RequestSetCapture:
      SetPointerCapture(Window, Message.Value <> 0);
    RequestSetPointerLock:
      SetPointerLock(Window, Message.Value <> 0);
    RequestEnableWindow:
      EnableWindow(Window, Message.Value <> 0);
    RequestSetOwner:
      { A window that is not this program's cannot own it: refused. }
      if (Message.Code = 0) or (OwnWindowNumbered(Client, Message.Code) <> nil) then
        SetWindowOwner(Window, OwnWindowNumbered(Client, Message.Code));
    RequestSetPointerShape:
      SetPointerArea(Window, LongWord(Message.Value), MakeRectangle(Message.Left, Message.Top, Message.Width,
        Message.Height), Message.Code);
    RequestSetWindowFlags:
      SetWindowFlags(Window, LongWord(Message.Value));
    RequestSetSizeLimits:
      SetWindowSizeLimits(Window, Message.Left, Message.Top, Message.Width, Message.Height);
    RequestSetWindowOpacity:
      SetWindowOpacity(Window, Message.Value);
    RequestSetSurfaceScaling:
      SetSurfaceScaling(Window, Message.SurfaceWidth, Message.SurfaceHeight,
        MakeRectangle(Message.Left, Message.Top, Message.Width, Message.Height), Message.Code,
        LongWord(Message.Value));
  end;
end;

procedure ServeClient(Client: TClient);
var
  Message: TWindowMessage;
  Handles: array[0..0] of Int64;
  Length: QWord;
  HandleCount: QWord;
  Error: LongInt;
  Served: LongInt;
begin
  for Served := 1 to MessagesPerTurn do
  begin
    Handles[0] := -1;
    Error := ReceiveMessage(Client.Channel, @Message, SizeOf(Message), Length, Handles, HandleCount);
    if Error = ErrorWouldBlock then
      Exit;
    if Error <> ErrorNone then
    begin
      DisconnectClient(Client);
      Exit;
    end;
    if HandleCount = 0 then
      Handles[0] := -1;
    if Length = SizeOf(Message) then
      CarryOut(Client, Message, Handles[0])
    else if Handles[0] >= 0 then
      CloseHandle(Handles[0]);
  end;
end;

end.
