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
  Values to text: into a string, a stream or a file, through the
  streaming writer.
}
unit Json.Serialization;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Json.Options,
  Json.Values;

function JsonValueToText(Value: TJsonValue; const Options: TJsonWriterOptions): string;
procedure WriteJsonValue(Value: TJsonValue; Output: TStream; const Options: TJsonWriterOptions);
{ Writes the file anew. A failure part way leaves part of it: for a file
  that is always whole, write another name and rename it over. }
procedure SaveJsonFile(Value: TJsonValue; const FileName: string; const Options: TJsonWriterOptions);

implementation

uses
  Json.Writer;

function JsonValueToText(Value: TJsonValue; const Options: TJsonWriterOptions): string;
var
  Writer: TJsonWriter;
begin
  Writer := TJsonWriter.Create(Options);
  try
    Writer.Value(Value);
    Result := Writer.Text;
  finally
    Writer.Free;
  end;
end;

procedure WriteJsonValue(Value: TJsonValue; Output: TStream; const Options: TJsonWriterOptions);
var
  Writer: TJsonWriter;
begin
  Writer := TJsonWriter.Create(Output, Options);
  try
    Writer.Value(Value);
    Writer.Flush;
  finally
    Writer.Free;
  end;
end;

procedure SaveJsonFile(Value: TJsonValue; const FileName: string; const Options: TJsonWriterOptions);
var
  Output: TFileStream;
begin
  Output := TFileStream.Create(FileName, fmCreate);
  try
    WriteJsonValue(Value, Output, Options);
  finally
    Output.Free;
  end;
end;

end.
