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

(*
  Text subtitles: the cues of the chosen subtitle track (each a start, a
  length and its text), collected as the demuxer hands their packets
  out, and the text to show at a time.

  A packet's text depends on the codec: plain UTF-8 (Matroska
  S_TEXT/UTF8, SubRip in MP4, WebVTT cue bodies), whose HTML-like tags
  (<i>, <b>, <font ...>) are left out; or an ASS/SSA event (S_TEXT/ASS,
  S_TEXT/SSA: ReadOrder, Layer, Style, Name, margins, Effect, Text),
  whose text follows the eighth comma, its {...} overrides left out and
  \N a new line. Lines are joined with " / " for the one line the
  video shows.

  Plain logic (make apps-test).
*)
unit MediaPlayer.Subtitles;

{$mode objfpc}
{$H+}

interface

type
  TSubtitleCue = record
    Start, Duration: Int64;
    Text: string;
  end;

  TSubtitleCues = class
  private
    FCues: array of TSubtitleCue;
  public
    { Adds a cue (one already there with the same start is replaced). }
    procedure Add(Start, Duration: Int64; const Text: string);
    procedure Clear;
    { The text of the cues showing at Time, '' if none. }
    function TextAt(Time: Int64): string;
    function Count: LongInt;
  end;

{ A subtitle packet's text for people, by the track's codec name. }
function SubtitleText(const Data: string; const CodecName: string): string;
{ Whether the subtitles of a codec name can be shown (text ones). }
function IsTextSubtitle(const CodecName: string): Boolean;

implementation

uses
  SysUtils;

procedure TSubtitleCues.Add(Start, Duration: Int64; const Text: string);
var
  Index, Position: LongInt;
begin
  if Text = '' then
    Exit;
  for Index := 0 to High(FCues) do
    if FCues[Index].Start = Start then
    begin
      FCues[Index].Duration := Duration;
      FCues[Index].Text := Text;
      Exit;
    end;
  { Kept in order of start. }
  Position := Length(FCues);
  while (Position > 0) and (FCues[Position - 1].Start > Start) do
    Dec(Position);
  SetLength(FCues, Length(FCues) + 1);
  for Index := High(FCues) downto Position + 1 do
    FCues[Index] := FCues[Index - 1];
  FCues[Position].Start := Start;
  FCues[Position].Duration := Duration;
  FCues[Position].Text := Text;
end;

procedure TSubtitleCues.Clear;
begin
  FCues := nil;
end;

function TSubtitleCues.Count: LongInt;
begin
  Result := Length(FCues);
end;

function TSubtitleCues.TextAt(Time: Int64): string;
var
  Index: LongInt;
  Duration: Int64;
begin
  Result := '';
  for Index := 0 to High(FCues) do
  begin
    if FCues[Index].Start > Time then
      Break;
    Duration := FCues[Index].Duration;
    { A cue without a length shows until the next one. }
    if Duration <= 0 then
      if Index < High(FCues) then
        Duration := FCues[Index + 1].Start - FCues[Index].Start
      else
        Duration := 4000000;
    if Time < FCues[Index].Start + Duration then
    begin
      if Result <> '' then
        Result := Result + ' / ';
      Result := Result + FCues[Index].Text;
    end;
  end;
end;

function IsTextSubtitle(const CodecName: string): Boolean;
var
  Name: string;
begin
  Name := UpperCase(CodecName);
  Result := (Copy(Name, 1, 7) = 'S_TEXT/') or (Name = 'D_WEBVTT/SUBTITLES') or (Name = 'TX3G') or
    (Name = 'WVTT') or (Name = 'S_TEXT');
end;

(* Text without the parts between Open and Close ("<...>", "{...}"). *)
function WithoutMarkup(const Text: string; Open, Close: Char): string;
var
  Index: LongInt;
  Inside: Boolean;
begin
  Result := '';
  Inside := False;
  for Index := 1 to Length(Text) do
    if Text[Index] = Open then
      Inside := True
    else if Inside and (Text[Index] = Close) then
      Inside := False
    else if not Inside then
      Result := Result + Text[Index];
end;

{ Lines (CR, LF, ASS's \N and \n) joined with " / ", spaces trimmed. }
function OneLine(const Text: string): string;
var
  Lines: string;
  Index: LongInt;
  Part: string;
begin
  Lines := StringReplace(Text, '\N', #10, [rfReplaceAll]);
  Lines := StringReplace(Lines, '\n', #10, [rfReplaceAll]);
  Lines := StringReplace(Lines, #13, '', [rfReplaceAll]);
  Result := '';
  Part := '';
  for Index := 1 to Length(Lines) + 1 do
    if (Index > Length(Lines)) or (Lines[Index] = #10) then
    begin
      Part := Trim(Part);
      if Part <> '' then
      begin
        if Result <> '' then
          Result := Result + ' / ';
        Result := Result + Part;
      end;
      Part := '';
    end
    else
      Part := Part + Lines[Index];
end;

function SubtitleText(const Data: string; const CodecName: string): string;
var
  Name, Body: string;
  Commas, Index: LongInt;
begin
  Name := UpperCase(CodecName);
  Body := Data;
  if (Name = 'S_TEXT/ASS') or (Name = 'S_TEXT/SSA') then
  begin
    Commas := 0;
    Index := 1;
    while (Index <= Length(Body)) and (Commas < 8) do
    begin
      if Body[Index] = ',' then
        Inc(Commas);
      Inc(Index);
    end;
    if Commas = 8 then
      Body := Copy(Body, Index, MaxInt);
    Body := WithoutMarkup(Body, '{', '}');
  end
  else
    Body := WithoutMarkup(Body, '<', '>');
  { The few entities SubRip and WebVTT text uses. }
  Body := StringReplace(Body, '&amp;', '&', [rfReplaceAll]);
  Body := StringReplace(Body, '&lt;', '<', [rfReplaceAll]);
  Body := StringReplace(Body, '&gt;', '>', [rfReplaceAll]);
  Body := StringReplace(Body, '&nbsp;', ' ', [rfReplaceAll]);
  Result := OneLine(Body);
end;

end.
