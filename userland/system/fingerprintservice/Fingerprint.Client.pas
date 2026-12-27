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
  The fingerprint service's API for programs (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): the readers,
  enrolment (with its progress), verification, the list of a user's
  fingers, deleting them. login verifies the user logging in with
  VerifyFingerprint when they have fingers enrolled.
}
unit Fingerprint.Client;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Fingerprint.Messages;

type
  { Told of an enrolment's or verification's progress: Code a
    FingerprintEvent*, Stage of Stages, Retry a FingerprintRetry* (0:
    a stage done). }
  TFingerprintProgress = procedure(Code: LongWord; Stage, Stages, Retry: LongInt) of object;

  TFingerprintClient = class
  private
    FChannel: Int64;
    FProblem: string;
    function Call(Code: LongWord; Value: LongInt; const Text: string; Timeout: Int64;
      Progress: TFingerprintProgress; out Answer: TFingerprintMessage): LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    function Connect: Boolean;
    { "name device firmware=... templates=N touches=N location state[ serial=...]"
      lines. }
    function Readers(out Lines: TStringArray): LongInt;
    function Enroll(const UserName: string; Finger: LongInt; Progress: TFingerprintProgress): LongInt;
    { Matched: the finger is one of UserName's. Retry: why a touch could
      not be read (0: it was). }
    function Verify(const UserName: string; TimeoutMilliseconds: LongInt; Progress: TFingerprintProgress;
      out Matched: Boolean; out Retry: LongInt): LongInt;
    function List(const UserName: string; out Fingers: TStringArray): LongInt;
    { Finger 0: every finger. }
    function Delete(const UserName: string; Finger: LongInt): LongInt;
    procedure Cancel;
    property Problem: string read FProblem;
  end;

{ True if UserName has fingers enrolled and a reader is there (asked of
  the service, briefly). }
function HasFingerprints(const UserName: string): Boolean;
{ Waits up to TimeoutMilliseconds for a touch: True if it is one of
  UserName's fingers. }
function VerifyFingerprint(const UserName: string; TimeoutMilliseconds: LongInt): Boolean;

implementation

uses
  Sys.Objects;

const
  QuickAnswerMilliseconds = 3000;
  EnrollMilliseconds = 180000;

constructor TFingerprintClient.Create;
begin
  inherited Create;
  FChannel := -1;
end;

destructor TFingerprintClient.Destroy;
begin
  if FChannel >= 0 then
    CloseHandle(FChannel);
  inherited Destroy;
end;

function TFingerprintClient.Connect: Boolean;
begin
  if FChannel < 0 then
    FChannel := ConnectPort(FingerprintPortName);
  Result := FChannel >= 0;
  if not Result then
    FProblem := 'the fingerprint service is not running';
end;

function TFingerprintClient.Call(Code: LongWord; Value: LongInt; const Text: string; Timeout: Int64;
  Progress: TFingerprintProgress; out Answer: TFingerprintMessage): LongInt;
begin
  Answer := Default(TFingerprintMessage);
  FProblem := '';
  if not Connect then
    Exit(ErrorNotConnected);
  Result := SendFingerprintMessage(FChannel, NewFingerprintMessage(Code, Value, Text));
  if Result <> ErrorNone then
    Exit;
  repeat
    Result := ReceiveFingerprintMessage(FChannel, Timeout, Answer);
    if Result <> ErrorNone then
      Exit;
    if (Answer.Code = FingerprintEventProgress) or (Answer.Code = FingerprintEventTouch) then
    begin
      if Assigned(Progress) then
        Progress(Answer.Code, Answer.Value, Answer.Value2, Answer.Status);
      Continue;
    end;
  until Answer.Code = Code;
  Result := Answer.Status;
  FProblem := MessageText(Answer);
end;

function TFingerprintClient.Readers(out Lines: TStringArray): LongInt;
var
  Answer: TFingerprintMessage;
begin
  Lines := nil;
  Result := Call(FingerprintAskReaders, 0, '', QuickAnswerMilliseconds, nil, Answer);
  if Result = ErrorNone then
    Lines := Trim(MessageText(Answer)).Split([#10]);
  if Result = ErrorNone then
    FProblem := '';
end;

function TFingerprintClient.Enroll(const UserName: string; Finger: LongInt; Progress: TFingerprintProgress): LongInt;
var
  Answer: TFingerprintMessage;
begin
  Result := Call(FingerprintAskEnroll, Finger, UserName, EnrollMilliseconds, Progress, Answer);
end;

function TFingerprintClient.Verify(const UserName: string; TimeoutMilliseconds: LongInt;
  Progress: TFingerprintProgress; out Matched: Boolean; out Retry: LongInt): LongInt;
var
  Answer: TFingerprintMessage;
begin
  Matched := False;
  Retry := 0;
  Result := Call(FingerprintAskVerify, TimeoutMilliseconds, UserName, Int64(TimeoutMilliseconds) +
    QuickAnswerMilliseconds, Progress, Answer);
  if Result = ErrorNone then
  begin
    Matched := Answer.Value = 1;
    Retry := Answer.Value2;
  end;
end;

function TFingerprintClient.List(const UserName: string; out Fingers: TStringArray): LongInt;
var
  Answer: TFingerprintMessage;
begin
  Fingers := nil;
  Result := Call(FingerprintAskList, 0, UserName, QuickAnswerMilliseconds, nil, Answer);
  if (Result = ErrorNone) and (Answer.Value > 0) then
    Fingers := Trim(MessageText(Answer)).Split([#10]);
  if Result = ErrorNone then
    FProblem := '';
end;

function TFingerprintClient.Delete(const UserName: string; Finger: LongInt): LongInt;
var
  Answer: TFingerprintMessage;
begin
  Result := Call(FingerprintAskDelete, Finger, UserName, QuickAnswerMilliseconds, nil, Answer);
end;

procedure TFingerprintClient.Cancel;
begin
  if FChannel >= 0 then
    SendFingerprintMessage(FChannel, NewFingerprintMessage(FingerprintAskCancel, 0, ''));
end;

function HasFingerprints(const UserName: string): Boolean;
var
  Client: TFingerprintClient;
  Lines, Fingers: TStringArray;
begin
  Client := TFingerprintClient.Create;
  try
    Result := (Client.Readers(Lines) = ErrorNone) and (Length(Lines) > 0) and (Lines[0] <> '') and
      (Client.List(UserName, Fingers) = ErrorNone) and (Length(Fingers) > 0);
  finally
    Client.Free;
  end;
end;

function VerifyFingerprint(const UserName: string; TimeoutMilliseconds: LongInt): Boolean;
var
  Client: TFingerprintClient;
  Matched: Boolean;
  Retry: LongInt;
begin
  Client := TFingerprintClient.Create;
  try
    Result := (Client.Verify(UserName, TimeoutMilliseconds, nil, Matched, Retry) = ErrorNone) and Matched;
  finally
    Client.Free;
  end;
end;

end.
