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
  QMI against Linux: every ath11k message record's layout against gcc's
  for Linux's qmi.h, and every message table of ath11k's qmi.c encoded
  by the Pascal encoder (Qualcomm.QmiEncoding) and decoded by its
  decoder against what Linux's qmi_encdec.c, compiled on the host, made
  of the same structure (WirelessTest.QualcommWirelessQmiMessages.inc,
  tools/WirelessTest/make-qualcomm-qmi.py).
}
unit WirelessTest.QualcommQmi;

{$mode objfpc}{$H+}

interface

procedure TestQualcommQmi;

implementation

uses
  SysUtils,
  TestChecks,
  Qualcomm.QmiEncoding,
  QualcommWireless.QmiMessages;

{$I WirelessTest.QualcommWirelessQmiMessages.inc}

const
  SampleSpace = 65536;

type
  TSampleBuffer = array[0..SampleSpace - 1] of Byte;

var
  Expected, Decoded: TSampleBuffer;
  Encoded: array[0..SampleSpace + QmiHeaderSize - 1] of Byte;

procedure FillFromRuns(const Runs: string; var Buffer: TSampleBuffer);
var
  Position, Colon, Comma, Offset, Index: Integer;
  Hex: string;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  Position := 1;
  while Position <= Length(Runs) do
  begin
    Colon := Pos(':', Runs, Position);
    Comma := Pos(',', Runs, Colon);
    Offset := StrToInt(Copy(Runs, Position, Colon - Position));
    Hex := Copy(Runs, Colon + 1, Comma - Colon - 1);
    for Index := 0 to Length(Hex) div 2 - 1 do
      Buffer[Offset + Index] := StrToInt('$' + Copy(Hex, 2 * Index + 1, 2));
    Position := Comma + 1;
  end;
end;

procedure TestSample(const Sample: TAth11kQmiSample);
var
  Length, Status: Integer;
  Bytes: TByteArray;
begin
  FillFromRuns(Sample.Structure, Expected);
  Length := QmiEncodeMessage(QmiRequest, $1234, 7, Sample.Elements, @Expected, @Encoded[0], SizeOf(Encoded));
  Check((Length > 0) and (BytesToHex(@Encoded[0], Length) = Sample.Encoded),
    'ath11k qmi: ' + Sample.Name + ' encodes as Linux encodes it (' + IntToStr(Length) + ' bytes)');
  Bytes := HexToBytes(Sample.Encoded);
  FillChar(Decoded, SizeOf(Decoded), 0);
  Status := QmiDecodeMessage(@Bytes[0], System.Length(Bytes), Sample.Elements, @Decoded);
  Check((Status >= 0) and CompareMem(@Decoded, @Expected, SizeOf(Decoded)),
    'ath11k qmi: ' + Sample.Name + ' decodes to Linux''s structure');
end;

procedure TestErrors;
var
  Request: TQmiWlanfwHostCapReqMsgV01;
  Bytes: TByteArray;
  Response: TQmiWlanfwHostCapRespMsgV01;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.GpiosValid := 1;
  Request.GpiosLen := 33;
  Check(QmiEncodeMessage(QmiRequest, QmiWlanfwHostCapReqV01, 1, @QmiWlanfwHostCapReqMsgV01Elements[0], @Request,
    @Encoded[0], SizeOf(Encoded)) = QmiErrorInvalidArgument, 'ath11k qmi: a data length past elem_len is refused');
  Request.GpiosLen := 0;
  Request.NumClientsValid := 1;
  Check(QmiEncodeMessage(QmiRequest, QmiWlanfwHostCapReqV01, 1, @QmiWlanfwHostCapReqMsgV01Elements[0], @Request,
    @Encoded[0], QmiHeaderSize + 5) = QmiErrorTooSmall, 'ath11k qmi: a short buffer is refused');
  { A response whose mandatory TLV type is unknown (0x03). }
  Bytes := HexToBytes('02010034000700' + '03040000000000');
  FillChar(Response, SizeOf(Response), 0);
  Check(QmiDecodeMessage(@Bytes[0], System.Length(Bytes), @QmiWlanfwHostCapRespMsgV01Elements[0], @Response) =
    QmiErrorInvalidArgument, 'ath11k qmi: an unknown mandatory TLV is refused');
  { An unknown optional TLV (0x20) is skipped. }
  Bytes := HexToBytes('0201003400' + '0c00' + '0204000100' + '3000' + '200100' + 'ff');
  FillChar(Response, SizeOf(Response), 0);
  Check((QmiDecodeMessage(@Bytes[0], System.Length(Bytes), @QmiWlanfwHostCapRespMsgV01Elements[0], @Response) >= 0) and
    (Response.Resp.Result = 1) and (Response.Resp.Error = $30), 'ath11k qmi: an unknown optional TLV is skipped');
end;

procedure TestQualcommQmi;
var
  Index: Integer;
begin
  CheckAth11kQmiLayouts;
  Check(SizeOf(TQmiHeader) = 7, 'qmi: struct qmi_header is 7 bytes');
  for Index := 0 to High(Ath11kQmiSamples) do
    TestSample(Ath11kQmiSamples[Index]);
  TestErrors;
end;

end.
