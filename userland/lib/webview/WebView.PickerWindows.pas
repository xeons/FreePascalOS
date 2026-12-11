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
  The pickers of form controls, shown with libcontrols' own parts for a
  view (the browser's for a page in a content process, the engine's in
  a program's own view):

  - date, month and week: a month calendar (Controls.Calendar) dropped
    below the field; a day clicked (or Enter) is taken, as its month
    or its ISO week for month and week (the week numbers shown);
  - time: the time picker (Controls.DateTimePicker, seconds when the
    step asks for them) and OK, dropped below the field;
  - datetime-local: the calendar with the time picker and OK below it;
  - colour: the colour dialog (Controls.ColorDialog);
  - file: the open dialog (Controls.FileDialog) with several files when
    the input has multiple and the accept attribute as its filter; the
    files are read here, at most PickedFilesLimit bytes together.

  min and max bound the calendar. Escape or a click outside closes a
  drop-down without a choice. One picker is open at a time: another
  closes it first.
}
unit WebView.PickerWindows;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom.FormControls,
  Controls.Window,
  WebView.PickerValues,
  WebView.FormPickers;

type
  TFormPickerAnswered = procedure(constref Answer: TFormPickerAnswer) of object;

{ Shows Request's picker for a view whose top-left is at (OriginX,
  OriginY) of Window's pixels; Answered hears the choice, or Chosen
  False when it closed without one. }
procedure ShowFormPicker(Window: TControlWindow; OriginX, OriginY: LongInt; constref Request: TFormPickerRequest;
  Answered: TFormPickerAnswered);
{ Closes the drop-down picker that is open (without a choice). }
procedure CloseFormPicker;
{ Owner (whose method Answered was) is going: it hears no answer. }
procedure ForgetFormPickerAnswer(Owner: TObject);
{ Reads the files at Paths for a page: False when they come to more than
  PickedFilesLimit bytes together or one cannot be read (Files then
  holds none). }
function ReadPickedFiles(const Paths: array of string; out Files: TSelectedFiles): Boolean;

implementation

uses
  Classes,
  DateUtils,
  Abi.SystemCalls,
  Windowing.Connection,
  Controls.Base,
  Controls.Keys,
  Controls.Popups,
  Controls.Buttons,
  Controls.Calendar,
  Controls.CalendarDates,
  Controls.DateFormats,
  Controls.DateTimePicker,
  Controls.ColorDialog,
  Controls.FileDialog;

type
  { The calendar of a drop-down: Escape closes it, Enter takes the day
    under the cursor. }
  TDropCalendar = class(TCalendar)
  protected
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  end;

  { The time picker of a drop-down: Escape closes it, Enter takes the
    time (OnAccept). }
  TDropTimePicker = class(TDateTimePicker)
  public
    OnAccept: TControlEvent;
  protected
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  end;

  { One drop-down picker while it is open. }
  TPickerDrop = class
  private
    FRequest: TFormPickerRequest;
    FAnswered: TFormPickerAnswered;
    FPopup: TPopupWindow;
    FCalendar: TDropCalendar;
    FTime: TDropTimePicker;
    FDone: Boolean;
    procedure Answer(const Value: string);
    procedure DayPicked(Sender: TControl);
    procedure OkClicked(Sender: TControl);
    procedure Dismissed(Sender: TControl);
    function TimeValue: string;
  public
    constructor Create(Window: TControlWindow; OriginX, OriginY: LongInt; constref Request: TFormPickerRequest;
      Answered: TFormPickerAnswered);
    procedure Close;
  end;

var
  OpenDrop: TPickerDrop;
  LastFileFolder: string;
  { Who hears the colour or file dialog's answer (cleared when it goes
    while the dialog is open). }
  DialogAnswered: TFormPickerAnswered;

const
  DropGap = 6;
  OkWidth = 64;
  OkHeight = 24;
  TimeHeight = 26;

function TDropCalendar.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if (Code = KeyEscape) or (Code = KeyF4) or ((Code = KeyArrowUp) and ((Modifiers and ModifierAlt) <> 0)) then
  begin
    if (Host <> nil) and (Host.OwnerWindow is TPopupWindow) then
      TPopupWindow(Host.OwnerWindow).Dismiss;
    Exit(True);
  end;
  Result := inherited KeyDown(Code, Character, Modifiers);
end;

function TDropTimePicker.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if Code = KeyEscape then
  begin
    if (Host <> nil) and (Host.OwnerWindow is TPopupWindow) then
      TPopupWindow(Host.OwnerWindow).Dismiss;
    Exit(True);
  end;
  if IsEnterKey(Code) and Assigned(OnAccept) then
  begin
    OnAccept(Self);
    Exit(True);
  end;
  Result := inherited KeyDown(Code, Character, Modifiers);
end;

function CalendarDateOf(constref Parts: TDateParts): TCalendarDate;
begin
  Result := MakeCalendarDate(Parts.Year, Parts.Month, Parts.Day);
end;

function DatePartsOf(const Date: TCalendarDate): TDateParts;
begin
  Result.Year := Date.Year;
  Result.Month := Date.Month;
  Result.Day := Date.Day;
end;

{ The day a value of the kind stands for (its first day), False none. }
function DayOfValue(Kind: TFormPickerKind; const Value: string; Last: Boolean; out Day: TCalendarDate): Boolean;
var
  Parts: TDateParts;
  Time: TTimeParts;
  Year, Month, Week: LongInt;
begin
  Day := NoCalendarDate;
  Result := False;
  case Kind of
    FormPickerDate:
      Result := ParseDateValue(Value, Parts);
    FormPickerDateTime:
      Result := ParseDateTimeValue(Value, Parts, Time) or ParseDateValue(Copy(Value, 1, 10), Parts);
    FormPickerMonth:
      if ParseMonthValue(Value, Year, Month) then
      begin
        Parts.Year := Year;
        Parts.Month := Month;
        if Last then
          Parts.Day := DaysInMonthOf(Year, Month)
        else
          Parts.Day := 1;
        Result := True;
      end;
    FormPickerWeek:
      if ParseWeekValue(Value, Year, Week) then
      begin
        Parts := MondayOfIsoWeek(Year, Week);
        if Last then
          Parts := DatePartsOf(AddDays(CalendarDateOf(Parts), 6));
        Result := True;
      end;
  end;
  if Result then
    Day := CalendarDateOf(Parts);
end;

constructor TPickerDrop.Create(Window: TControlWindow; OriginX, OriginY: LongInt;
  constref Request: TFormPickerRequest; Answered: TFormPickerAnswered);
var
  Width, Height, CalendarWidth, CalendarHeight, Top: LongInt;
  Day: TCalendarDate;
  Ok: TButton;
  Date: TDateParts;
  Time: TTimeParts;
  Parts: TDateTimeParts;
  Seconds: Boolean;
begin
  inherited Create;
  FRequest := Request;
  FAnswered := Answered;
  FPopup := TPopupWindow.CreatePopup(Window, Window.ScreenLeft + Unscaled(OriginX + Request.X),
    Window.ScreenTop + Unscaled(OriginY + Request.Y + Request.Height), 10, 10);
  FPopup.OnDismiss := @Dismissed;
  Width := 0;
  Height := 0;
  if Request.Kind <> FormPickerTime then
  begin
    FCalendar := TDropCalendar.Create(FPopup.Root);
    FCalendar.ShowWeekNumbers := Request.Kind = FormPickerWeek;
    if DayOfValue(Request.Kind, Request.Minimum, False, Day) then
      FCalendar.MinDate := Day;
    if DayOfValue(Request.Kind, Request.Maximum, True, Day) then
      FCalendar.MaxDate := Day;
    if DayOfValue(Request.Kind, Request.Value, False, Day) then
      FCalendar.Date := Day;
    FCalendar.GetPreferredSize(CalendarWidth, CalendarHeight);
    FCalendar.SetBounds(0, 0, CalendarWidth, CalendarHeight);
    Width := CalendarWidth;
    Height := CalendarHeight;
    if Request.Kind <> FormPickerDateTime then
      FCalendar.OnDatePicked := @DayPicked;
  end;
  if Request.Kind in [FormPickerTime, FormPickerDateTime] then
  begin
    Seconds := StepWantsSeconds(Request.Step);
    FTime := TDropTimePicker.Create(FPopup.Root);
    FTime.OnAccept := @OkClicked;
    FTime.Kind := DateTimeKindTime;
    FTime.Format := DateTimeFormatCustom;
    if Seconds then
      FTime.CustomPattern := 'HH:mm:ss'
    else
      FTime.CustomPattern := 'HH:mm';
    Parts := FTime.Value;
    if ParseTimeValue(Request.Value, Time) or ParseDateTimeValue(Request.Value, Date, Time) then
    begin
      Parts.Hour := Time.Hour;
      Parts.Minute := Time.Minute;
      Parts.Second := Time.Second;
    end
    else
    begin
      Parts.Hour := 12;
      Parts.Minute := 0;
      Parts.Second := 0;
    end;
    FTime.Value := Parts;
    if Width < 180 then
      Width := 180;
    Top := Height + DropGap;
    FTime.SetBounds(DropGap, Top, Width - 3 * DropGap - OkWidth, TimeHeight);
    Ok := TButton.Create(FPopup.Root);
    Ok.Text := 'OK';
    Ok.IsDefault := True;
    Ok.SetBounds(Width - DropGap - OkWidth, Top + (TimeHeight - OkHeight) div 2, OkWidth, OkHeight);
    Ok.OnClick := @OkClicked;
    Height := Top + TimeHeight + DropGap;
  end;
  FPopup.SetClientSize(Width, Height);
  if FCalendar <> nil then
    FCalendar.SetFocus
  else
    FTime.SetFocus;
  FPopup.Popup;
end;

function TPickerDrop.TimeValue: string;
var
  Time: TTimeParts;
begin
  Time.Hour := FTime.Value.Hour;
  Time.Minute := FTime.Value.Minute;
  Time.Second := FTime.Value.Second;
  Result := TimeValueText(Time, StepWantsSeconds(FRequest.Step));
end;

procedure TPickerDrop.Answer(const Value: string);
var
  Reply: TFormPickerAnswer;
begin
  if FDone then
    Exit;
  FDone := True;
  Reply := Default(TFormPickerAnswer);
  Reply.PickerId := FRequest.PickerId;
  Reply.Chosen := True;
  Reply.Value := Value;
  if Assigned(FAnswered) then
    FAnswered(Reply);
  FPopup.Dismiss;
end;

procedure TPickerDrop.DayPicked(Sender: TControl);
var
  Parts: TDateParts;
  Year, Week: LongInt;
begin
  Parts := DatePartsOf(FCalendar.Date);
  case FRequest.Kind of
    FormPickerMonth:
      Answer(MonthValueText(Parts.Year, Parts.Month));
    FormPickerWeek:
      begin
        IsoWeekOfDate(Parts, Year, Week);
        Answer(WeekValueText(Year, Week));
      end;
  else
    Answer(DateValueText(Parts));
  end;
end;

procedure TPickerDrop.OkClicked(Sender: TControl);
begin
  if FRequest.Kind = FormPickerDateTime then
  begin
    if IsNoDate(FCalendar.Date) then
      Exit;
    Answer(DateValueText(DatePartsOf(FCalendar.Date)) + 'T' + TimeValue);
  end
  else
    Answer(TimeValue);
end;

procedure TPickerDrop.Dismissed(Sender: TControl);
var
  Reply: TFormPickerAnswer;
begin
  if OpenDrop = Self then
    OpenDrop := nil;
  if not FDone then
  begin
    FDone := True;
    Reply := Default(TFormPickerAnswer);
    Reply.PickerId := FRequest.PickerId;
    if Assigned(FAnswered) then
      FAnswered(Reply);
  end;
  { The pop-up frees itself (posted); this goes with it. }
  Free;
end;

procedure TPickerDrop.Close;
begin
  FPopup.Dismiss;
end;

procedure CloseFormPicker;
begin
  if OpenDrop <> nil then
    OpenDrop.Close;
end;

procedure ForgetFormPickerAnswer(Owner: TObject);
begin
  if (OpenDrop <> nil) and (TMethod(OpenDrop.FAnswered).Data = Pointer(Owner)) then
    OpenDrop.FAnswered := nil;
  if TMethod(DialogAnswered).Data = Pointer(Owner) then
    DialogAnswered := nil;
end;

procedure TellDialogAnswer(constref Reply: TFormPickerAnswer);
var
  Answered: TFormPickerAnswered;
begin
  Answered := DialogAnswered;
  DialogAnswered := nil;
  if Assigned(Answered) then
    Answered(Reply);
end;

function ReadPickedFiles(const Paths: array of string; out Files: TSelectedFiles): Boolean;
var
  Index: Integer;
  Total: Int64;
  Stream: TFileStream;
  Stamp: TDateTime;
begin
  Files := nil;
  Total := 0;
  SetLength(Files, Length(Paths));
  try
    for Index := 0 to High(Paths) do
    begin
      Stream := TFileStream.Create(Paths[Index], fmOpenRead or fmShareDenyNone);
      try
        Inc(Total, Stream.Size);
        if Total > PickedFilesLimit then
        begin
          Files := nil;
          Exit(False);
        end;
        SetLength(Files[Index].Contents, Stream.Size);
        if Stream.Size > 0 then
          Stream.ReadBuffer(Files[Index].Contents[0], Stream.Size);
      finally
        Stream.Free;
      end;
      Files[Index].Name := ExtractFileName(Paths[Index]);
      Files[Index].MediaType := MediaTypeOfFileName(Paths[Index]);
      if FileAge(Paths[Index], Stamp) then
        Files[Index].LastModified := DateTimeToUnix(Stamp) * 1000
      else
        Files[Index].LastModified := 0;
    end;
    Result := True;
  except
    on Exception do
    begin
      Files := nil;
      Result := False;
    end;
  end;
end;

procedure ChooseColor(constref Request: TFormPickerRequest);
var
  Dialog: TColorDialog;
  Rgb: LongWord;
  Reply: TFormPickerAnswer;
begin
  if not ParseColorValue(Request.Value, Rgb) then
    Rgb := 0;
  Reply := Default(TFormPickerAnswer);
  Reply.PickerId := Request.PickerId;
  Dialog := TColorDialog.CreateColorDialog('Colour', $FF000000 or Rgb);
  try
    if Dialog.Execute then
    begin
      Reply.Chosen := True;
      Reply.Value := ColorValueText(Dialog.Color and $FFFFFF);
    end;
  finally
    Dialog.Free;
  end;
  TellDialogAnswer(Reply);
end;

procedure ChooseFiles(constref Request: TFormPickerRequest);
var
  Dialog: TOpenFileDialog;
  Paths: array of string;
  Reply: TFormPickerAnswer;
  Title: string;
begin
  Reply := Default(TFormPickerAnswer);
  Reply.PickerId := Request.PickerId;
  if LastFileFolder = '' then
    LastFileFolder := GetUserDir;
  if Request.Multiple then
    Title := 'Choose files to upload'
  else
    Title := 'Choose a file to upload';
  Dialog := TOpenFileDialog.CreateFileDialog(Title, LastFileFolder, '');
  try
    if AcceptFilterList(Request.Accept) <> '' then
      Dialog.SetFilters(AcceptFilterList(Request.Accept));
    Dialog.MultiSelect := Request.Multiple;
    if Dialog.Execute then
    begin
      Paths := nil;
      if Request.Multiple and (Length(Dialog.Paths) > 0) then
        Paths := Dialog.Paths
      else if Dialog.Path <> '' then
      begin
        SetLength(Paths, 1);
        Paths[0] := Dialog.Path;
      end;
      LastFileFolder := Dialog.Folder;
      if (Length(Paths) > 0) and ReadPickedFiles(Paths, Reply.Files) then
        Reply.Chosen := True;
    end;
  finally
    Dialog.Free;
  end;
  TellDialogAnswer(Reply);
end;

procedure ShowFormPicker(Window: TControlWindow; OriginX, OriginY: LongInt; constref Request: TFormPickerRequest;
  Answered: TFormPickerAnswered);
var
  Reply: TFormPickerAnswer;
begin
  CloseFormPicker;
  case Request.Kind of
    FormPickerColor, FormPickerFile:
      begin
        { A dialog already open (one per program) answers first. }
        if Assigned(DialogAnswered) then
        begin
          Reply := Default(TFormPickerAnswer);
          Reply.PickerId := Request.PickerId;
          Answered(Reply);
          Exit;
        end;
        DialogAnswered := Answered;
        if Request.Kind = FormPickerColor then
          ChooseColor(Request)
        else
          ChooseFiles(Request);
      end;
    FormPickerDate, FormPickerMonth, FormPickerWeek, FormPickerTime, FormPickerDateTime:
      if Window <> nil then
        OpenDrop := TPickerDrop.Create(Window, OriginX, OriginY, Request, Answered)
      else
      begin
        Reply := Default(TFormPickerAnswer);
        Reply.PickerId := Request.PickerId;
        Answered(Reply);
      end;
  end;
end;

end.
