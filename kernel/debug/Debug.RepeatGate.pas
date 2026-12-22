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

{ A gate for a log line that may repeat many times a second (a firmware
  event the hardware raises over and over): the line is written the
  first time, whenever it changes, and otherwise at most once a
  RepeatGateIntervalMilliseconds, saying how many were left out
  between. A line is told apart by a key the caller gives (a number, or
  RepeatGateTextKey of its text).

  The gate takes no lock: its caller serializes (each gate belongs to
  one place in the code, which runs under a lock of its own, such as
  the AML interpreter's). Not for interrupt handlers: the caller writes
  the line. }
unit Debug.RepeatGate;

{$mode objfpc}

interface

const
  RepeatGateIntervalMilliseconds = 60000;

type
  TRepeatGate = record
    Used: Boolean;
    LastKey: QWord;
    LastWrittenAt: QWord;
    LeftOut: LongWord;
  end;

{ True when the line is to be written now; LeftOut is then how many
  lines with the same key were left out since the last one written. }
function PassRepeatGate(var Gate: TRepeatGate; Key: QWord; out LeftOut: LongWord): Boolean;

{ A key for a line of text (FNV-1a). }
function RepeatGateTextKey(Text: PChar): QWord;

{ Within a message: " (N like it left out)" when LeftOut > 0. }
procedure DebugWriteLeftOut(LeftOut: LongWord);

implementation

uses
  Kernel.Clock,
  Debug.Output;

procedure DebugWriteLeftOut(LeftOut: LongWord);
begin
  if LeftOut = 0 then
    Exit;
  DebugWrite(' (');
  DebugWriteDecimal(LeftOut);
  DebugWrite(' like it left out)');
end;

function PassRepeatGate(var Gate: TRepeatGate; Key: QWord; out LeftOut: LongWord): Boolean;
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  LeftOut := 0;
  Result := (not Gate.Used) or (Key <> Gate.LastKey) or
    (Now - Gate.LastWrittenAt >= RepeatGateIntervalMilliseconds);
  if Result then
  begin
    if Gate.Used and (Key = Gate.LastKey) then
      LeftOut := Gate.LeftOut;
    Gate.Used := True;
    Gate.LastKey := Key;
    Gate.LastWrittenAt := Now;
    Gate.LeftOut := 0;
  end
  else if Gate.LeftOut < High(LongWord) then
    Inc(Gate.LeftOut);
end;

{$push}{$Q-}{$R-} { FNV-1a multiplies modulo 2^64 }
function RepeatGateTextKey(Text: PChar): QWord;
const
  FnvOffsetBasis = QWord($CBF29CE484222325);
  FnvPrime = QWord($00000100000001B3);
begin
  Result := FnvOffsetBasis;
  if Text = nil then
    Exit;
  while Text^ <> #0 do
  begin
    Result := (Result xor Byte(Text^)) * FnvPrime;
    Inc(Text);
  end;
end;
{$pop}

end.
