{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The FreePascalOS part of TEventLog (fcl-base). The system has no log
    daemon: its services write their own logs, /var/log/NAME.log (the
    service manager points their output there). The "system log" of
    TEventLog is the same: a file log in /var/log named after the
    program (or its Identification), or in the temporary folder when
    /var/log cannot be written. Part of the FreePascalOS patches to Free
    Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

const
  SystemLogFolder = '/var/log/';

{ True if FileName can be written: opened for writing, or made. }
function CanWriteLogFile(const FileName : String) : Boolean;
var
  Handle : THandle;
begin
  if FileExists(FileName) then
    Handle := FileOpen(FileName, fmOpenWrite)
  else
    Handle := FileCreate(FileName);
  Result := Handle <> THandle(-1);
  if Result then
    FileClose(Handle);
end;

Function TEventLog.DefaultFileName : String;
var
  LogName : String;
begin
  if Identification <> '' then
    LogName := Identification + '.log'
  else
    LogName := ChangeFileExt(ExtractFileName(ParamStr(0)), '.log');
  if CanWriteLogFile(SystemLogFolder + LogName) then
    Result := SystemLogFolder + LogName
  else
    Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + LogName;
end;

Procedure TEventLog.ActivateSystemLog;
begin
  CheckIdentification;
  ActivateFileLog;
end;

Procedure TEventLog.DeActivateSystemLog;
begin
  DeActivateFileLog;
end;

procedure TEventLog.WriteSystemLog(EventType : TEventType; const Msg : String);
begin
  WriteFileLog(EventType, Msg);
end;

Function TEventLog.RegisterMessageFile(AFileName : String) : Boolean;
begin
  Result := True;
end;

Function TEventLog.UnRegisterMessageFile : Boolean;
begin
  Result := True;
end;

function TEventLog.MapTypeToCategory(EventType: TEventType): Word;
begin
  Result := 0;
end;

function TEventLog.MapTypeToEventID(EventType: TEventType): DWord;
begin
  Result := 0;
end;

function TEventLog.MapTypeToEvent(EventType: TEventType): DWord;
begin
  Result := 0;
end;
