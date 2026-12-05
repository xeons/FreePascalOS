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
  Making and changing scheduling groups, the same from the Control
  Panel's Processors page and the task manager's Groups tab: a dialog
  with the group's name and the group it goes in (for a new one), its
  weight among its siblings and an optional cap - a share of one
  processor in every period. OK sends the changes to the system
  settings service as an administrator (SystemPanels.Administrator:
  groups are root's), and what it refuses is said in a message box
  before the dialog closes. Also removing a group (after asking) and
  putting a process in a group.
}
unit SystemPanels.GroupDialog;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Windowing.Windows;

{ A new group (Parent: the group chosen, or 0); True if made. }
function CreateGroupWithDialog(Owner: TWindow; ParentId: LongWord): Boolean;
{ Group's weight and cap; True if changed. }
function EditGroupWithDialog(Owner: TWindow; const Group: TAbiSchedulingGroup): Boolean;
{ Asks, then removes the group (it must be empty); True if removed. }
function DeleteGroupAsked(Owner: TWindow; const Group: TAbiSchedulingGroup): Boolean;
{ Asks which group process ProcessId (named Name) goes in; True if
  moved. }
function MoveProcessWithDialog(Owner: TWindow; ProcessId: QWord; const Name: string; CurrentGroup: LongWord): Boolean;

implementation

uses
  SysUtils,
  Sys.SystemSettings,
  Sys.SchedulingGroups,
  Controls.Base,
  Controls.Labels,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.NumericUpDown,
  Controls.CommonDialogs,
  Controls.Dialogs,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  SystemPanels.SchedulingText,
  SystemPanels.GroupList,
  SystemPanels.Report;

const
  { Logical units. }
  DialogWidth = 380;
  CaptionWidth = 96;
  RowHeight = 28;
  FieldHeight = 22;
  ProgramName = 'Scheduling Groups';

type
  TGroupDialog = class(TCommonDialog)
  private
    FIsNew: Boolean;
    FGroup: TAbiSchedulingGroup;
    FNameEdit: TEditBox;
    FParentBox: TComboBox;
    FParentIds: TStringArray;
    FWeight: TNumericUpDown;
    FCapped: TCheckBox;
    FCapPercent: TNumericUpDown;
    FPeriod: TNumericUpDown;
    FMadeId: LongWord;
    procedure CappedChanged(Sender: TControl);
    function AddCaption(const Text: string; Top: LongInt): TLabel;
    function Send(var Request: TSystemSettingsRequest; const What: string): Boolean;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
  public
    constructor CreateFor(AOwner: TWindow; const AGroup: TAbiSchedulingGroup; IsNew: Boolean; ParentId: LongWord);
  end;

function TGroupDialog.AddCaption(const Text: string; Top: LongInt): TLabel;
begin
  Result := TLabel.Create(Root);
  Result.Text := Text;
  Result.SetBounds(DialogMargin + 4, Top + 3, CaptionWidth - 6, 18);
end;

constructor TGroupDialog.CreateFor(AOwner: TWindow; const AGroup: TAbiSchedulingGroup; IsNew: Boolean;
  ParentId: LongWord);
var
  Top, Left, Height, Index: LongInt;
  Captions: TStringArray;
  Note: TLabel;
  DialogTitle: string;
begin
  if IsNew then
    DialogTitle := 'New Scheduling Group'
  else
    DialogTitle := StrPas(@AGroup.Name[0]) + ' - Scheduling Group';
  Height := DialogMargin + 5 * RowHeight + 40 + DialogButtonHeight + DialogMargin;
  inherited CreateDialog(DialogTitle, DialogWidth, Height, AOwner);
  FIsNew := IsNew;
  FGroup := AGroup;
  Left := DialogMargin + CaptionWidth;
  Top := DialogMargin + 4;
  AddCaption('&Name:', Top);
  FNameEdit := TEditBox.Create(Root);
  FNameEdit.SetBounds(Left, Top, DialogWidth - Left - DialogMargin, FieldHeight);
  FNameEdit.Text := StrPas(@AGroup.Name[0]);
  FNameEdit.Enabled := IsNew;
  Inc(Top, RowHeight);
  AddCaption('&In group:', Top);
  FParentBox := TComboBox.Create(Root);
  FParentBox.SetBounds(Left, Top, DialogWidth - Left - DialogMargin, FieldHeight);
  ListGroupChoices(ListSchedulingGroups, Captions, FParentIds);
  for Index := 0 to High(Captions) do
    FParentBox.Items.Add(Captions[Index]);
  FParentBox.ItemIndex := 0;
  for Index := 0 to High(FParentIds) do
    if FParentIds[Index] = IntToStr(ParentId) then
      FParentBox.ItemIndex := Index;
  FParentBox.Enabled := IsNew;
  Inc(Top, RowHeight);
  AddCaption('&Weight:', Top);
  FWeight := TNumericUpDown.Create(Root);
  FWeight.SetBounds(Left, Top, 80, FieldHeight);
  FWeight.SetRange(1, 10000);
  FWeight.Increment := 10;
  if AGroup.Weight = 0 then
    FWeight.Value := 100
  else
    FWeight.Value := AGroup.Weight;
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := '100 each: equal shares';
  Note.SetBounds(Left + 88, Top + 3, DialogWidth - Left - 88 - DialogMargin, 18);
  Inc(Top, RowHeight + 4);
  FCapped := TCheckBox.Create(Root);
  FCapped.Text := '&Limit it to';
  FCapped.SetBounds(DialogMargin + 4, Top + 2, CaptionWidth - 4, 18);
  FCapped.Checked := AGroup.QuotaNanoseconds <> 0;
  FCapped.OnChange := @CappedChanged;
  FCapPercent := TNumericUpDown.Create(Root);
  FCapPercent.SetBounds(Left, Top, 80, FieldHeight);
  FCapPercent.SetRange(1, 100 * AbiMaximumProcessors);
  FCapPercent.Increment := 5;
  if AGroup.QuotaNanoseconds <> 0 then
    FCapPercent.Value := CapPercent(AGroup.QuotaNanoseconds, AGroup.PeriodNanoseconds)
  else
    FCapPercent.Value := 50;
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := '% of one processor';
  Note.SetBounds(Left + 88, Top + 3, DialogWidth - Left - 88 - DialogMargin, 18);
  Inc(Top, RowHeight);
  AddCaption('&Period:', Top);
  FPeriod := TNumericUpDown.Create(Root);
  FPeriod.SetBounds(Left, Top, 80, FieldHeight);
  FPeriod.SetRange(1, 1000);
  FPeriod.Increment := 10;
  if AGroup.PeriodNanoseconds <> 0 then
    FPeriod.Value := AGroup.PeriodNanoseconds div NanosecondsPerMillisecond
  else
    FPeriod.Value := DefaultGroupPeriodNanoseconds div NanosecondsPerMillisecond;
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'ms (1 - 1000)';
  Note.SetBounds(Left + 88, Top + 3, DialogWidth - Left - 88 - DialogMargin, 18);
  Inc(Top, RowHeight);
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'Over 100% spreads the cap over several processors.';
  Note.SetBounds(DialogMargin + 4, Top, DialogWidth - 2 * DialogMargin - 4, 18);
  AddOkAndCancel(DialogWidth, Height);
  CappedChanged(nil);
end;

procedure TGroupDialog.CappedChanged(Sender: TControl);
begin
  FCapPercent.Enabled := FCapped.Checked;
  FPeriod.Enabled := FCapped.Checked;
end;

procedure TGroupDialog.Showing;
begin
  if FIsNew then
    FocusControl(FNameEdit)
  else
    FocusControl(FWeight);
  inherited Showing;
  Say('dialog ' + Title);
  SayControlPlace('group-name', Self, FNameEdit);
  SayControlPlace('group-weight', Self, FWeight);
  SayControlPlace('group-capped', Self, FCapped);
  SayControlPlace('group-cap', Self, FCapPercent);
  SayControlPlace('group-ok', Self, OkButton);
end;

function TGroupDialog.Send(var Request: TSystemSettingsRequest; const What: string): Boolean;
var
  Error: LongInt;
begin
  Error := SendAsAdministrator(Self, Request);
  Result := Error = ErrorNone;
  if not Result and (Error <> ErrorInterrupted) then
    ShowMessageBox(ProgramName, What + ':'#10 + SchedulingErrorText(Error) + '.', MessageOk, SignError, Self);
end;

function TGroupDialog.Accept: Boolean;
var
  Request: TSystemSettingsRequest;
  Name: string;
  Period, Quota: QWord;
begin
  Result := False;
  Name := Trim(FNameEdit.Text);
  if FIsNew then
  begin
    if Name = '' then
    begin
      ShowMessageBox(ProgramName, 'The group needs a name.', MessageOk, SignError, Self);
      Exit;
    end;
    Request := NewSystemSettingsRequest(SystemRequestCreateSchedulingGroup);
    SetRequestText(Request.Text, Name);
    Request.GroupId := StrToIntDef(FParentIds[FParentBox.ItemIndex], 0);
    if not Send(Request, 'The group could not be made') then
      Exit;
    FMadeId := FindSchedulingGroup(Name);
    FGroup.Id := FMadeId;
    Say('group-created ' + Name + ' ' + IntToStr(FMadeId));
  end;
  Period := QWord(FPeriod.IntegerValue) * NanosecondsPerMillisecond;
  Quota := 0;
  if FCapped.Checked then
    Quota := QuotaForPercent(FCapPercent.IntegerValue, Period);
  Request := NewSystemSettingsRequest(SystemRequestSetSchedulingGroupLimits);
  Request.GroupId := FGroup.Id;
  Request.Weight := FWeight.IntegerValue;
  Request.QuotaNanoseconds := Quota;
  Request.PeriodNanoseconds := Period;
  if not Send(Request, 'The weight and cap could not be set') then
    { A new group stays made: closing shows it with its defaults. }
    Exit(FIsNew);
  Say(Format('group-limits %s %d %d %d', [Name, FWeight.IntegerValue, Quota, Period]));
  Result := True;
end;

function CreateGroupWithDialog(Owner: TWindow; ParentId: LongWord): Boolean;
var
  Dialog: TGroupDialog;
begin
  Dialog := TGroupDialog.CreateFor(Owner, Default(TAbiSchedulingGroup), True, ParentId);
  try
    Result := Dialog.Execute;
  finally
    Dialog.Free;
  end;
end;

function EditGroupWithDialog(Owner: TWindow; const Group: TAbiSchedulingGroup): Boolean;
var
  Dialog: TGroupDialog;
begin
  Dialog := TGroupDialog.CreateFor(Owner, Group, False, Group.ParentId);
  try
    Result := Dialog.Execute;
  finally
    Dialog.Free;
  end;
end;

function DeleteGroupAsked(Owner: TWindow; const Group: TAbiSchedulingGroup): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Name: string;
begin
  Result := False;
  Name := StrPas(@Group.Name[0]);
  if Group.Members + Group.Children > 0 then
  begin
    ShowMessageBox(ProgramName, 'The group ' + Name + ' still has processes or groups in it.'#10'Move them out first.',
      MessageOk, SignInformation, Owner);
    Exit;
  end;
  if ShowMessageBox(ProgramName, 'Remove the scheduling group ' + Name + '?', MessageYesNo, SignQuestion,
     Owner) <> ResultYes then
    Exit;
  Request := NewSystemSettingsRequest(SystemRequestDeleteSchedulingGroup);
  Request.GroupId := Group.Id;
  Error := SendAsAdministrator(Owner, Request);
  Result := Error = ErrorNone;
  if Result then
    Say('group-deleted ' + Name)
  else if Error <> ErrorInterrupted then
    ShowMessageBox(ProgramName, 'The group could not be removed:'#10 + SchedulingErrorText(Error) + '.', MessageOk,
      SignError, Owner);
end;

type
  TMoveDialog = class(TCommonDialog)
  private
    FGroups: TComboBox;
    FIds: TStringArray;
  protected
    procedure Showing; override;
  public
    constructor CreateFor(AOwner: TWindow; const Name: string; CurrentGroup: LongWord);
  end;

constructor TMoveDialog.CreateFor(AOwner: TWindow; const Name: string; CurrentGroup: LongWord);
const
  Width = 340;
  Height = DialogMargin + 24 + 30 + DialogButtonHeight + DialogMargin + 8;
var
  Caption: TLabel;
  Captions: TStringArray;
  Index: Integer;
begin
  inherited CreateDialog('Move to Scheduling Group', Width, Height, AOwner);
  Caption := TLabel.Create(Root);
  Caption.ShowsMnemonic := False;
  Caption.Text := 'Put ' + Name + ' (and what it starts) in:';
  Caption.SetBounds(DialogMargin + 4, DialogMargin + 4, Width - 2 * DialogMargin, 18);
  FGroups := TComboBox.Create(Root);
  FGroups.SetBounds(DialogMargin + 4, DialogMargin + 28, Width - 2 * DialogMargin - 8, FieldHeight);
  ListGroupChoices(ListSchedulingGroups, Captions, FIds);
  for Index := 0 to High(Captions) do
    FGroups.Items.Add(Captions[Index]);
  FGroups.ItemIndex := 0;
  for Index := 0 to High(FIds) do
    if FIds[Index] = IntToStr(CurrentGroup) then
      FGroups.ItemIndex := Index;
  AddOkAndCancel(Width, Height);
end;

procedure TMoveDialog.Showing;
begin
  FocusControl(FGroups);
  inherited Showing;
  Say('dialog ' + Title);
  SayControlPlace('move-group', Self, FGroups);
  SayControlPlace('move-ok', Self, OkButton);
end;

function MoveProcessWithDialog(Owner: TWindow; ProcessId: QWord; const Name: string; CurrentGroup: LongWord): Boolean;
var
  Dialog: TMoveDialog;
  Request: TSystemSettingsRequest;
  Error: LongInt;
  GroupId: LongWord;
begin
  Result := False;
  Dialog := TMoveDialog.CreateFor(Owner, Name, CurrentGroup);
  try
    if not Dialog.Execute or (Dialog.FGroups.ItemIndex < 0) then
      Exit;
    GroupId := StrToIntDef(Dialog.FIds[Dialog.FGroups.ItemIndex], 0);
  finally
    Dialog.Free;
  end;
  Request := NewSystemSettingsRequest(SystemRequestMoveToSchedulingGroup);
  Request.ProcessId := ProcessId;
  Request.GroupId := GroupId;
  Error := SendAsAdministrator(Owner, Request);
  Result := Error = ErrorNone;
  if Result then
    Say(Format('moved %d %d', [ProcessId, GroupId]))
  else if Error <> ErrorInterrupted then
    ShowMessageBox(ProgramName, Name + ' could not be moved:'#10 + SchedulingErrorText(Error) + '.', MessageOk,
      SignError, Owner);
end;

end.
