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
  rtl-objpas, rtl-generics, rtl-unicode, rtl-extra, hash, paszlib, libtar, regexpr: the smaller packages.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program RtlSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, FmtBCD, Generics.Collections, UComplex, Objects, Matrix, Serial, MD5, SHA1, CRC, HMAC,
  ZStream, Zipper, LibTar, RegExpr, UTF8Bidi, SampleChecks;

var
  Numbers: specialize TDictionary<string, Integer>;
  Value: TBCD;
  Compressed, Unpacked: Classes.TMemoryStream; { Objects has a TMemoryStream too }
  Compressor: TCompressionStream;
  Decompressor: TDecompressionStream;
  Text: string;
  Expression: TRegExpr;
  Z: Complex;
begin
  Value := StrToBCD('1.25');
  CheckSample(BCDToStr(Value * 2) = '2.5', 'FmtBCD');
  Numbers := specialize TDictionary<string, Integer>.Create;
  try
    Numbers.Add('answer', 42);
    CheckSample(Numbers['answer'] = 42, 'TDictionary');
  finally
    Numbers.Free;
  end;
  Z := cinit(3, 4);
  CheckSample(Abs(cmod(Z) - 5) < 1e-9, 'UComplex');
  CheckSample(MD5Print(MD5String('abc')) = '900150983cd24fb0d6963f7d28e17f72', 'MD5');
  CheckSample(SHA1Print(SHA1String('abc')) = 'a9993e364706816aba3e25717850c26c9cd0d89d', 'SHA1');
  CheckSample(HMACMD5('key', 'The quick brown fox jumps over the lazy dog') = '80070713463e7749b90c2dc24911e275', 'HMAC-MD5');
  Text := 'FreePascalOS FreePascalOS FreePascalOS';
  Compressed := Classes.TMemoryStream.Create;
  Unpacked := Classes.TMemoryStream.Create;
  try
    Compressor := TCompressionStream.Create(clMax, Compressed);
    Compressor.WriteBuffer(Text[1], Length(Text));
    Compressor.Free;
    Compressed.Position := 0;
    Decompressor := TDecompressionStream.Create(Compressed);
    Unpacked.CopyFrom(Decompressor, Length(Text));
    Decompressor.Free;
    CheckSample((Unpacked.Size = Length(Text)) and CompareMem(Unpacked.Memory, @Text[1], Length(Text)), 'zstream');
  finally
    Unpacked.Free;
    Compressed.Free;
  end;
  Expression := TRegExpr.Create('F(ree)(Pascal)OS');
  try
    CheckSample(Expression.Exec('on FreePascalOS') and (Expression.Match[2] = 'Pascal'), 'TRegExpr');
  finally
    Expression.Free;
  end;
  CheckSample(TZipper.ClassName = 'TZipper', 'TZipper');
  CheckSample(TTarWriter.ClassName = 'TTarWriter', 'TTarWriter');
  CheckSample(SerOpen('/dev/no-such-serial-port') = -1, 'SerOpen');
  FinishSample('rtl');
end.
