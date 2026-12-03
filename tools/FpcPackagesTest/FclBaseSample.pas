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
  fcl-base on FreePascalOS: an INI file in memory, base64, the AVL tree,
  a URI, an expression, CSV, the custom application and the event log,
  each checked. One of the samples make fpc-packages-test compiles
  against the system's units (tools/FpcPackagesTest).
}
program FclBaseSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, IniFiles, Base64, AVL_Tree, URIParser, fpexprpars, CsvDocument, CustApp, EventLog,
  SampleChecks;

var
  Ini: TMemIniFile;
  Tree: TAVLTree;
  Uri: TURI;
  Parser: TFPExpressionParser;
  Csv: TCSVDocument;
  Log: TEventLog;
begin
  Ini := TMemIniFile.Create('');
  try
    Ini.WriteString('Section', 'Key', 'Value');
    CheckSample(Ini.ReadString('Section', 'Key', '') = 'Value', 'TMemIniFile');
  finally
    Ini.Free;
  end;
  CheckSample(DecodeStringBase64(EncodeStringBase64('FreePascalOS')) = 'FreePascalOS', 'base64');
  Tree := TAVLTree.Create;
  try
    Tree.Add(Pointer(3));
    Tree.Add(Pointer(1));
    Tree.Add(Pointer(2));
    CheckSample(Tree.Count = 3, 'TAVLTree');
  finally
    Tree.Free;
  end;
  Uri := ParseURI('http://example.org:8080/path/file.html?q=1');
  CheckSample((Uri.Host = 'example.org') and (Uri.Port = 8080), 'ParseURI');
  Parser := TFPExpressionParser.Create(nil);
  try
    Parser.Expression := '6 * 7';
    CheckSample(Parser.Evaluate.ResInteger = 42, 'TFPExpressionParser');
  finally
    Parser.Free;
  end;
  Csv := TCSVDocument.Create;
  try
    Csv.CSVText := 'a,b' + LineEnding + '1,2' + LineEnding;
    CheckSample(Csv.Cells[1, 1] = '2', 'TCSVDocument');
  finally
    Csv.Free;
  end;
  Log := TEventLog.Create(nil);
  try
    Log.LogType := ltFile;
    Log.FileName := GetTempDir(False) + 'fclbasesample.log';
    CheckSample(Log.FileName <> '', 'TEventLog');
  finally
    Log.Free;
  end;
  CheckSample(TCustomApplication.ClassName = 'TCustomApplication', 'TCustomApplication');
  FinishSample('fcl-base');
end.
