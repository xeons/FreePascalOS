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
  The HD Audio codecs of the report: each codec of each controller
  dumped by the kernel now (HardwareDataHdAudioCodec), saved as the
  answers it gave (hdaudio/codec-0000-00-1f.3-0.bin) and laid out as
  Linux's codec proc file (hdaudio/codec-0000-00-1f.3-0.txt,
  HardwareReport.CodecText), with a line each in report.txt.
}
unit HardwareReport.HdAudio;

{$mode objfpc}{$H+}

interface

uses
  HardwareReport.Writer;

procedure DescribeHdAudioCodecs(Writer: TReportWriter);

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Sys.HardwareData,
  HardwareReport.CodecText;

const
  MaximumCodecs = 64;

function LongAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

procedure DescribeHdAudioCodecs(Writer: TReportWriter);
var
  Index: Integer;
  Dump: TBytes;
  Error: LongInt;
  Name: string;
  Lines: TStringList;
begin
  Writer.Section('HD Audio codecs');
  for Index := 0 to MaximumCodecs - 1 do
  begin
    Error := ReadLiveHardwareBytes(HardwareDataHdAudioCodec, Index, HdAudioCodecDumpMaximumBytes, Dump);
    if Error <> ErrorNone then
    begin
      if Error <> ErrorNotFound then
        Writer.NoteProblem('HD Audio codecs: error ' + IntToStr(Error) + ' (hwreport must run as root)')
      else if Index = 0 then
        Writer.Line('  (none: no HD Audio controller with a codec was set up)');
      Exit;
    end;
    if Length(Dump) < SizeOf(TAbiHdAudioCodecDump) then
      Continue;
    Name := Format('hdaudio/codec-%.4x-%.2x-%.2x.%d-%d', [LongAt(Dump, 0), LongAt(Dump, 4), LongAt(Dump, 8),
      LongAt(Dump, 12), LongAt(Dump, 16)]);
    Writer.SaveBinary(Name + '.bin', Dump);
    Lines := TStringList.Create;
    try
      try
        DescribeCodecDump(Dump, Lines);
      except
        on Failure: Exception do
          Lines.Add('(the dump could not be laid out: ' + Failure.Message + ')');
      end;
      Writer.SaveText(Name + '.txt', Lines);
    finally
      Lines.Free;
    end;
    Writer.Line(Format('  PCI %.4x:%.2x:%.2x.%d codec %d: %s, %d answers -> %s.txt', [LongAt(Dump, 0), LongAt(Dump, 4),
      LongAt(Dump, 8), LongAt(Dump, 12), LongAt(Dump, 16), CodecDumpTitle(Dump), LongAt(Dump, 20), Name]));
  end;
end;

end.
