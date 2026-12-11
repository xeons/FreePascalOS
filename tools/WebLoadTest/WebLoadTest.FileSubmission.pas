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
  A file chosen in a file input's picker reaches the form encoder: the
  file is put in the input's state as the web view does with the
  picker's answer (SetInputFiles), then the form is submitted the way a
  click does (WebView.Forms, BuildFormSubmission) and the way
  form.submit() does (the script bindings, through the site), and both
  bodies are checked part by part: the text field in the form's
  encoding (windows-1252 here), the file with its name, type and bytes.
}
unit WebLoadTest.FileSubmission;

{$mode objfpc}
{$H+}

interface

procedure RunFileSubmissionTests;

implementation

uses
  SysUtils,
  TestChecks,
  Url.Records,
  Web.Dom,
  Web.Dom.FormControls,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Script.PageScripting,
  WebView.Forms,
  WebLoadTest.Server;

const
  FormPage = '<!DOCTYPE html><meta charset="utf-8"><title>Upload</title>' +
    '<form id="f" method="post" enctype="multipart/form-data" action="sent.html" accept-charset="windows-1252">' +
    '<input name="note" value="caf'#$C3#$A9'"><input type="file" name="upload" id="up"></form>';
  FileBytes = 'line one'#13#10'line two'#0'end';

type
  TFileSubmissionConditions = class
  public
    Navigable: TNavigable;
    Site: TTestSite;
    function Loaded: Boolean;
    function Sent: Boolean;
  end;

function TFileSubmissionConditions.Loaded: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and (Navigable.State = LoadingComplete) and
    (Navigable.ActiveDocument.GetElementById('up') <> nil);
end;

function TFileSubmissionConditions.Sent: Boolean;
begin
  Result := Site.RequestCount('POST https://u.test/sent.html') > 0;
end;

function PickedFile: TSelectedFile;
var
  Index: Integer;
begin
  Result := Default(TSelectedFile);
  Result.Name := 'notes.txt';
  Result.MediaType := 'text/plain';
  Result.LastModified := 1700000000000;
  SetLength(Result.Contents, Length(FileBytes));
  for Index := 1 to Length(FileBytes) do
    Result.Contents[Index - 1] := Ord(FileBytes[Index]);
end;

function BoundaryOf(const ContentType: string): string;
var
  At: Integer;
begin
  At := Pos('boundary=', ContentType);
  if At = 0 then
    Result := ''
  else
    Result := Copy(ContentType, At + Length('boundary='), MaxInt);
end;

function ExpectedBody(const Boundary: string): string;
begin
  Result := '--' + Boundary + #13#10 +
    'Content-Disposition: form-data; name="note"'#13#10#13#10 + 'caf'#$E9#13#10 +
    '--' + Boundary + #13#10 +
    'Content-Disposition: form-data; name="upload"; filename="notes.txt"'#13#10 +
    'Content-Type: text/plain'#13#10#13#10 + FileBytes + #13#10 +
    '--' + Boundary + '--'#13#10;
end;

procedure CheckPickedFileSubmits;
var
  Environment: TTestEnvironment;
  Conditions: TFileSubmissionConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Files: TSelectedFiles;
  Form, Input: TElement;
  Url: TUrlRecord;
  Options: TNavigateOptions;
  Body, Boundary, ContentType: string;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFileSubmissionConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  Conditions.Site := Environment.Site;
  try
    Environment.Site.AddRoute('u.test/form.html', 200, 'Content-Type: text/html', FormPage);
    Environment.Site.AddRoute('u.test/sent.html', 200, 'Content-Type: text/html', '<!DOCTYPE html><p>sent');
    Navigable.NavigateTo('https://u.test/form.html');
    Check(Environment.RunUntil(@Conditions.Loaded), 'file submission: the form page loaded');
    if Navigable.ActiveDocument = nil then
      Exit;
    Form := Navigable.ActiveDocument.GetElementById('f');
    Input := Navigable.ActiveDocument.GetElementById('up');
    SetLength(Files, 1);
    Files[0] := PickedFile;
    SetInputFiles(Input, Files);

    { As a click on a submit button builds it. }
    Check(BuildFormSubmission(Form, nil, Navigable.Loader, Url, Options),
      'file submission: the web view builds the submission');
    SetString(Body, PAnsiChar(@Options.Body[0]), Length(Options.Body));
    Boundary := BoundaryOf(Options.ContentType);
    Check((Options.Method = 'POST') and (Pos('multipart/form-data; boundary=', Options.ContentType) = 1) and
      (Boundary <> ''), 'file submission: a multipart POST (' + Options.ContentType + ')');
    Check(Body = ExpectedBody(Boundary), 'file submission: the web view''s body holds the picked file (' +
      StringReplace(Body, #13#10, '|', [rfReplaceAll]) + ')');

    { As form.submit() sends it. }
    Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('document.getElementById("f").submit()', 'test');
    Check(Environment.RunUntil(@Conditions.Sent), 'file submission: form.submit() posts');
    Body := Environment.Site.LastBody('POST https://u.test/sent.html');
    ContentType := HeadField(Environment.Site.LastHead('POST https://u.test/sent.html'), 'Content-Type');
    Boundary := BoundaryOf(ContentType);
    Check((Boundary <> '') and (Body = ExpectedBody(Boundary)),
      'file submission: form.submit() sends the picked file (' + ContentType + ' ' +
      StringReplace(Body, #13#10, '|', [rfReplaceAll]) + ')');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunFileSubmissionTests;
begin
  CheckPickedFileSubmits;
end;

end.
