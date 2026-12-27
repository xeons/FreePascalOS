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
  fingerprint: enrols and verifies fingers through the fingerprint
  service.

    fingerprint readers                     the readers
    fingerprint enroll [-u USER] [FINGER]   enrols a finger (the right
                                            index unless named:
                                            right-thumb ... left-little
                                            or 1-10)
    fingerprint verify [-u USER] [-t SECONDS]
                                            waits for a touch: 0 if it
                                            is one of the user's
                                            fingers, 1 if not
    fingerprint list [-u USER]              the user's fingers
    fingerprint delete [-u USER] FINGER|all

  -u names another user (root only); without it, the caller.
}
program fingerprint;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Fingerprint.Messages,
  Fingerprint.Client;

type
  TProgressPrinter = class
    procedure Show(Code: LongWord; Stage, Stages, Retry: LongInt);
  end;

var
  Client: TFingerprintClient;
  UserName: string;
  Seconds: LongInt;
  Operands: array of string;
  Printer: TProgressPrinter;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'fingerprint: ', Text);
  Halt(2);
end;

procedure Usage;
begin
  WriteLn(StdErr, 'Usage: fingerprint readers | enroll [-u USER] [FINGER] | verify [-u USER] [-t SECONDS] |');
  WriteLn(StdErr, '       list [-u USER] | delete [-u USER] FINGER|all');
  Halt(2);
end;

procedure Check(Status: LongInt; const What: string);
var
  Text: string;
begin
  if Status = ErrorNone then
    Exit;
  Text := Client.Problem;
  if Text = '' then
    Text := ErrorMessage(Status);
  Fail(What + ': ' + Text);
end;

procedure TProgressPrinter.Show(Code: LongWord; Stage, Stages, Retry: LongInt);
begin
  if Code = FingerprintEventTouch then
    WriteLn('touch the reader')
  else if Retry <> 0 then
    WriteLn(RetryText(Retry))
  else
    WriteLn(Format('stage %d of %d', [Stage, Stages]));
  Flush(Output);
end;

procedure ReadArguments;
var
  Index: LongInt;
begin
  UserName := '';
  Seconds := 15;
  Operands := nil;
  Index := 2;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-u') and (Index < ParamCount) then
    begin
      Inc(Index);
      UserName := ParamStr(Index);
    end
    else if (ParamStr(Index) = '-t') and (Index < ParamCount) then
    begin
      Inc(Index);
      Seconds := StrToIntDef(ParamStr(Index), 15);
    end
    else
      Insert(ParamStr(Index), Operands, Length(Operands));
    Inc(Index);
  end;
end;

function FingerOperand(Default: LongInt): LongInt;
begin
  if Length(Operands) = 0 then
    Exit(Default);
  if SameText(Operands[0], 'all') then
    Exit(0);
  Result := FingerOfName(Operands[0]);
  if Result = 0 then
    Fail('no such finger: ' + Operands[0]);
end;

procedure ShowReaders;
var
  Lines: TStringArray;
  Index: LongInt;
begin
  Check(Client.Readers(Lines), 'readers');
  if (Length(Lines) = 0) or (Lines[0] = '') then
  begin
    WriteLn('no fingerprint readers');
    Exit;
  end;
  for Index := 0 to High(Lines) do
    WriteLn(Lines[Index]);
end;

procedure Enroll;
var
  Finger: LongInt;
begin
  Finger := FingerOperand(2);
  if Finger = 0 then
    Fail('name one finger to enrol');
  WriteLn('enrolling ', FingerName(Finger), ': touch the reader each time it asks');
  Flush(Output);
  Check(Client.Enroll(UserName, Finger, @Printer.Show), 'enroll');
  WriteLn(FingerName(Finger), ' enrolled');
end;

procedure Verify;
var
  Matched: Boolean;
  Retry: LongInt;
begin
  WriteLn('touch the reader');
  Flush(Output);
  Check(Client.Verify(UserName, Seconds * 1000, nil, Matched, Retry), 'verify');
  if Retry <> 0 then
  begin
    WriteLn('not verified: ', RetryText(Retry));
    Halt(1);
  end;
  if not Matched then
  begin
    WriteLn('no match');
    Halt(1);
  end;
  WriteLn('verified');
end;

procedure List;
var
  Fingers: TStringArray;
  Index: LongInt;
begin
  Check(Client.List(UserName, Fingers), 'list');
  if Length(Fingers) = 0 then
    WriteLn('no fingers enrolled');
  for Index := 0 to High(Fingers) do
    WriteLn(Fingers[Index]);
end;

procedure DeleteFingers;
begin
  if Length(Operands) = 0 then
    Fail('name the finger to delete, or all');
  Check(Client.Delete(UserName, FingerOperand(0)), 'delete');
  WriteLn('deleted');
end;

var
  Command: string;

begin
  if ParamCount < 1 then
    Usage;
  Command := ParamStr(1);
  ReadArguments;
  Client := TFingerprintClient.Create;
  Printer := TProgressPrinter.Create;
  if not Client.Connect then
    Fail(Client.Problem);
  if Command = 'readers' then
    ShowReaders
  else if Command = 'enroll' then
    Enroll
  else if Command = 'verify' then
    Verify
  else if Command = 'list' then
    List
  else if Command = 'delete' then
    DeleteFingers
  else
    Usage;
  Client.Free;
  Printer.Free;
end.
