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
  A real-time policy for a process's threads (or one thread): Normal
  (back to its class's priority), first in first out or round robin at
  a priority of 16-30, or deadline with a runtime of every period, due
  by the deadline. The kernel lets root set any and others up to the
  process's real-time allowance; the dialog tries the call itself and,
  refused, asks an administrator through the system settings service.
  What the kernel refuses is said plainly - above all a deadline the
  processors' real-time share cannot take (admission control).
}
unit SystemPanels.RealTimeDialog;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Windowing.Windows;

{ Thread ThreadId of ProcessId (AllThreadsOfProcess: every thread), now
  scheduled as Current says; True if changed. }
function SetRealTimeWithDialog(Owner: TWindow; ProcessId, ThreadId: QWord; const Name: string;
  const Current: TAbiThreadSchedulingDetails): Boolean;

implementation

uses
  SysUtils,
  Sys.Threads,
  Sys.SystemSettings,
  Controls.Base,
  Controls.Labels,
  Controls.Toggles,
  Controls.NumericUpDown,
  Controls.CommonDialogs,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  SystemPanels.SchedulingText,
  SystemPanels.Report;

const
  { Logical units. }
  DialogWidth = 440;
  RowHeight = 26;
  FieldHeight = 22;
  CaptionWidth = 196;
  ProgramName = 'Real-Time Policy';
  LowestRealTimePriority = 16;
  HighestRealTimePriority = 30;

type
  TRealTimeDialog = class(TCommonDialog)
  private
    FProcessId: QWord;
    FThreadId: QWord;
    FName: string;
    FPolicies: array[SchedulingPolicyNormal..SchedulingPolicyDeadline] of TRadioButton;
    FPriority: TNumericUpDown;
    FRuntime: TNumericUpDown;
    FDeadline: TNumericUpDown;
    FPeriod: TNumericUpDown;
    function ChosenPolicy: LongWord;
    procedure PolicyChanged(Sender: TControl);
    function AddNumber(const Caption: string; Top: LongInt; Lowest, Highest, Value: Double): TNumericUpDown;
    function ApplyPolicy(Policy: LongWord): LongInt;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
  public
    constructor CreateFor(AOwner: TWindow; ProcessId, ThreadId: QWord; const Name: string;
      const Current: TAbiThreadSchedulingDetails);
  end;

function TRealTimeDialog.AddNumber(const Caption: string; Top: LongInt; Lowest, Highest, Value: Double):
  TNumericUpDown;
var
  Text: TLabel;
begin
  Text := TLabel.Create(Root);
  Text.Text := Caption;
  Text.SetBounds(DialogMargin + 24, Top + 3, CaptionWidth - 24, 18);
  Result := TNumericUpDown.Create(Root);
  Result.SetBounds(DialogMargin + CaptionWidth, Top, 100, FieldHeight);
  Result.SetRange(Lowest, Highest);
  Result.Value := Value;
end;

constructor TRealTimeDialog.CreateFor(AOwner: TWindow; ProcessId, ThreadId: QWord; const Name: string;
  const Current: TAbiThreadSchedulingDetails);
const
  Captions: array[SchedulingPolicyNormal..SchedulingPolicyDeadline] of string = ('&Normal (its class''s priority)',
    '&First in, first out', '&Round robin', '&Deadline');
var
  Top, Height: LongInt;
  Policy: LongWord;
  Note: TLabel;
  Priority: LongWord;
  Target: string;
begin
  Height := DialogMargin + 22 + 4 * RowHeight + 4 * RowHeight + 44 + DialogButtonHeight + DialogMargin;
  inherited CreateDialog(ProgramName + ' - ' + Name, DialogWidth, Height, AOwner);
  FProcessId := ProcessId;
  FThreadId := ThreadId;
  FName := Name;
  if ThreadId = AllThreadsOfProcess then
    Target := 'every thread of ' + Name
  else
    Target := 'thread ' + IntToStr(ThreadId) + ' of ' + Name;
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'How the kernel schedules ' + Target + ':';
  Note.SetBounds(DialogMargin + 4, DialogMargin + 2, DialogWidth - 2 * DialogMargin - 8, 18);
  Top := DialogMargin + 24;
  for Policy := SchedulingPolicyNormal to SchedulingPolicyDeadline do
  begin
    FPolicies[Policy] := TRadioButton.Create(Root);
    FPolicies[Policy].Text := Captions[Policy];
    FPolicies[Policy].SetBounds(DialogMargin + 4, Top, DialogWidth - 2 * DialogMargin - 8, 20);
    FPolicies[Policy].Checked := Policy = Current.Policy;
    FPolicies[Policy].OnChange := @PolicyChanged;
    Inc(Top, RowHeight);
  end;
  Priority := Current.BasePriority;
  if (Priority < LowestRealTimePriority) or (Priority > HighestRealTimePriority) then
    Priority := 20;
  FPriority := AddNumber('&Priority (16-30):', Top, LowestRealTimePriority, HighestRealTimePriority, Priority);
  Inc(Top, RowHeight);
  if Current.Policy = SchedulingPolicyDeadline then
  begin
    FRuntime := AddNumber('R&untime (microseconds):', Top, 10, 10000000,
      Current.Deadline.RuntimeNanoseconds div NanosecondsPerMicrosecond);
    FDeadline := AddNumber('D&eadline (microseconds):', Top + RowHeight, 100, 10000000,
      Current.Deadline.DeadlineNanoseconds div NanosecondsPerMicrosecond);
    FPeriod := AddNumber('Peri&od (microseconds):', Top + 2 * RowHeight, 100, 10000000,
      Current.Deadline.PeriodNanoseconds div NanosecondsPerMicrosecond);
  end
  else
  begin
    FRuntime := AddNumber('R&untime (microseconds):', Top, 10, 10000000, 2000);
    FDeadline := AddNumber('D&eadline (microseconds):', Top + RowHeight, 100, 10000000, 10000);
    FPeriod := AddNumber('Peri&od (microseconds):', Top + 2 * RowHeight, 100, 10000000, 10000);
  end;
  FRuntime.Increment := 100;
  FDeadline.Increment := 1000;
  FPeriod.Increment := 1000;
  Inc(Top, 3 * RowHeight + 6);
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'Real-time threads may take most of each second of a processor;';
  Note.SetBounds(DialogMargin + 4, Top, DialogWidth - 2 * DialogMargin - 8, 18);
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'deadline threads together must fit in that share.';
  Note.SetBounds(DialogMargin + 4, Top + 18, DialogWidth - 2 * DialogMargin - 8, 18);
  AddOkAndCancel(DialogWidth, Height);
  PolicyChanged(nil);
end;

function TRealTimeDialog.ChosenPolicy: LongWord;
var
  Policy: LongWord;
begin
  Result := SchedulingPolicyNormal;
  for Policy := SchedulingPolicyNormal to SchedulingPolicyDeadline do
    if FPolicies[Policy].Checked then
      Result := Policy;
end;

procedure TRealTimeDialog.PolicyChanged(Sender: TControl);
var
  Policy: LongWord;
begin
  Policy := ChosenPolicy;
  FPriority.Enabled := Policy in [SchedulingPolicyFirstInFirstOut, SchedulingPolicyRoundRobin];
  FRuntime.Enabled := Policy = SchedulingPolicyDeadline;
  FDeadline.Enabled := Policy = SchedulingPolicyDeadline;
  FPeriod.Enabled := Policy = SchedulingPolicyDeadline;
end;

procedure TRealTimeDialog.Showing;
var
  Policy: LongWord;
begin
  FocusControl(FPolicies[ChosenPolicy]);
  inherited Showing;
  Say('dialog ' + Title);
  for Policy := SchedulingPolicyNormal to SchedulingPolicyDeadline do
    SayControlPlace('realtime-policy-' + IntToStr(Policy), Self, FPolicies[Policy]);
  SayControlPlace('realtime-priority', Self, FPriority);
  SayControlPlace('realtime-ok', Self, OkButton);
end;

{ The kernel first (root, or within the process's allowance); refused,
  an administrator through the service. }
function TRealTimeDialog.ApplyPolicy(Policy: LongWord): LongInt;
var
  Status: Int64;
  Request: TSystemSettingsRequest;
  Runtime, Deadline, Period: QWord;
begin
  Runtime := QWord(FRuntime.IntegerValue) * NanosecondsPerMicrosecond;
  Deadline := QWord(FDeadline.IntegerValue) * NanosecondsPerMicrosecond;
  Period := QWord(FPeriod.IntegerValue) * NanosecondsPerMicrosecond;
  Status := SetProcessThreadScheduling(FProcessId, FThreadId, Policy, FPriority.IntegerValue, Runtime, Deadline,
    Period);
  if Status >= 0 then
    Exit(ErrorNone);
  Result := LongInt(-Status);
  if Result <> ErrorNotPermitted then
    Exit;
  Request := NewSystemSettingsRequest(SystemRequestSetThreadScheduling);
  Request.ProcessId := FProcessId;
  Request.ThreadId := FThreadId;
  Request.Policy := Policy;
  Request.Priority := FPriority.IntegerValue;
  Request.RuntimeNanoseconds := Runtime;
  Request.DeadlineNanoseconds := Deadline;
  Request.PeriodNanoseconds := Period;
  Result := SendAsAdministrator(Self, Request);
end;

function TRealTimeDialog.Accept: Boolean;
var
  Policy: LongWord;
  Error: LongInt;
  Why: string;
begin
  Result := False;
  Policy := ChosenPolicy;
  if (Policy = SchedulingPolicyDeadline) and
     ((FRuntime.IntegerValue > FDeadline.IntegerValue) or (FDeadline.IntegerValue > FPeriod.IntegerValue)) then
  begin
    ShowMessageBox(ProgramName, 'The runtime must fit in the deadline, and the deadline in the period.', MessageOk,
      SignError, Self);
    Exit;
  end;
  Error := ApplyPolicy(Policy);
  if Error = ErrorNone then
  begin
    Say(Format('realtime %d %d %s', [FProcessId, FThreadId, PolicyName(Policy)]));
    Exit(True);
  end;
  if Error = ErrorInterrupted then
    Exit;
  case Error of
    ErrorBusy:
      Why := Format('A runtime of %d of every %d microseconds does not fit'#10 +
        'in what is left of the processors'' real-time share'#10 +
        '(admission control). Shorten the runtime or lengthen the period.',
        [FRuntime.IntegerValue, FPeriod.IntegerValue]);
    ErrorInvalidArgument:
      Why := 'The kernel does not take these values:'#10 +
        'a runtime of at least 10 microseconds, a period of 100 microseconds to 10 seconds.';
  else
    Why := UpperCase(Copy(SchedulingErrorText(Error), 1, 1)) + Copy(SchedulingErrorText(Error), 2, MaxInt) + '.';
  end;
  Say('realtime-refused ' + IntToStr(Error));
  ShowMessageBox(ProgramName, 'The policy of ' + FName + ' could not be set.'#10#10 + Why, MessageOk, SignError, Self);
end;

function SetRealTimeWithDialog(Owner: TWindow; ProcessId, ThreadId: QWord; const Name: string;
  const Current: TAbiThreadSchedulingDetails): Boolean;
var
  Dialog: TRealTimeDialog;
begin
  Dialog := TRealTimeDialog.CreateFor(Owner, ProcessId, ThreadId, Name, Current);
  try
    Result := Dialog.Execute;
  finally
    Dialog.Free;
  end;
end;

end.
