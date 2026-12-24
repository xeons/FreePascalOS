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
  scan: scans pages with an eSCL scanner (docs/architecture/driver-framework-user-mode-u3.md,
  "Scanning"): a multifunction printer on USB, reached through the
  print service's pipe to it (IPP over USB carries eSCL too), or a
  scanner on the network by its eSCL URI.

    scan [-d PRINTER | -u http://host[:port]/eSCL] [-r DPI] [-m color|gray|lineart]
         [-f png|jpeg|pdf] [-o FILE]
        scans the flatbed (or the feeder when there is no flatbed) and
        writes PNG, JPEG or PDF (from -f, else FILE's extension, else
        PNG); several pages: FILE-2.png... or one PDF
    scan devices                  the print service's printers that scan
    scan caps [-d PRINTER | -u URI]   what the scanner offers
    scan discover [-s HOST:PORT] [-t SECONDS]
                                  the network's eSCL scanners by DNS-SD
}
program scan;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Image.Model,
  Image.Codecs,
  Image.Files,
  Ipp.Http,
  Ipp.Transports,
  Dnssd.Messages,
  Dnssd.Browser,
  Print.Client,
  Escl.Protocol,
  Scan.Documents;

var
  Client: TPrintClient;
  Device, Uri, OutputPath, Mode, OutputFormat: string;
  Resolution: LongInt;
  Root: string;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'scan: ', Text);
  Halt(1);
end;

procedure Usage;
begin
  WriteLn('usage: scan [-d PRINTER | -u http://host[:port]/eSCL] [-r DPI] [-m color|gray|lineart] [-f png|jpeg|pdf] [-o FILE]');
  WriteLn('       scan devices | caps [-d PRINTER | -u URI]');
  WriteLn('       scan discover [-s HOST:PORT] [-t SECONDS]');
  Halt(2);
end;

procedure Discover;
var
  Server: string;
  Seconds, Index, Status: LongInt;
  Lines: TStringArray;
begin
  Server := '';
  Seconds := 3;
  Index := 2;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-s') and (Index < ParamCount) then
      Server := ParamStr(Index + 1)
    else if (ParamStr(Index) = '-t') and (Index < ParamCount) then
      Seconds := StrToIntDef(ParamStr(Index + 1), 3)
    else
      Usage;
    Inc(Index, 2);
  end;
  Lines := DiscoveredLines(BrowseServices(ScannerServiceTypes, Server, Seconds * 1000, Status));
  if Status <> ErrorNone then
    Fail(Format('discover: no query could be sent (error %d)', [Status]));
  if Length(Lines) = 0 then
  begin
    WriteLn('no scanners answered');
    Exit;
  end;
  WriteLn('NAME  URI  MODEL');
  for Index := 0 to High(Lines) do
    WriteLn(StringReplace(Lines[Index], #9, '  ', [rfReplaceAll]));
end;

function ConnectService: Boolean;
begin
  if Client = nil then
  begin
    Client := TPrintClient.Create;
    if Client.Connect <> ErrorNone then
      FreeAndNil(Client);
  end;
  Result := Client <> nil;
end;

var
  ShownPin: Boolean = False;

{ An HTTP exchange with the scanner. }
function Exchange(const Method, Path, ContentType, Body: string; out Status: LongInt; out ResponseType, Location: string;
  out Response: TBytes): LongInt;
var
  Parsed: TPrinterUri;
  Transport: TTcpTransport;
  Connection: THttpConnection;
  Http: THttpResponse;
  BodyBytes: TBytes;
begin
  Status := 0;
  ResponseType := '';
  Location := '';
  Response := nil;
  BodyBytes := nil;
  SetLength(BodyBytes, Length(Body));
  if Body <> '' then
    Move(Body[1], BodyBytes[0], Length(Body));
  if Uri = '' then
  begin
    if not ConnectService then
      Fail('the print service does not run');
    Result := Client.HttpExchange(Device, Method, Path, ContentType, BodyBytes, Status, ResponseType, Location, Response);
    if (Result <> ErrorNone) and (Client.Problem <> '') then
      Fail(Client.Problem);
    Exit;
  end;
  if not ParsePrinterUri(Uri, Parsed) then
    Fail('give the scanner as http[s]://host[:port]/eSCL');
  Transport := TTcpTransport.Create;
  try
    Result := Transport.Connect(Parsed.Host, Parsed.Port);
    if Result <> ErrorNone then
      Exit;
    if Parsed.Secure then
    begin
      { A scanner's certificate is its own: taken, and shown. }
      Result := Transport.StartTls(Parsed.Host, '');
      if Result <> ErrorNone then
        Fail('TLS: ' + Transport.TlsError);
      if not ShownPin then
        WriteLn(StdErr, 'scan: the scanner''s certificate is ', Transport.PeerPin);
      ShownPin := True;
    end;
    Connection := THttpConnection.Create(Transport, Parsed.Host + ':' + IntToStr(Parsed.Port));
    try
      Result := Connection.Exchange(Method, Path, ContentType, BodyBytes, 120000, Http);
      Status := Http.Status;
      ResponseType := HttpField(Http, 'content-type');
      Location := HttpField(Http, 'location');
      Response := Http.Body;
    finally
      Connection.Free;
    end;
  finally
    Transport.Free;
  end;
end;

function BytesText(const Data: TBytes): string;
begin
  SetLength(Result, Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Result[1], Length(Data));
end;

function ReadCapabilities(out Capabilities: TScanCapabilities): Boolean;
var
  Status, HttpStatus: LongInt;
  ResponseType, Location: string;
  Response: TBytes;
begin
  Status := Exchange('GET', Root + '/ScannerCapabilities', '', '', HttpStatus, ResponseType, Location, Response);
  Result := (Status = ErrorNone) and (HttpStatus = 200) and ParseScanCapabilities(BytesText(Response), Capabilities);
end;

procedure ListDevices;
var
  Text: string;
  Lines, Fields: TStringArray;
  Index: LongInt;
  Capabilities: TScanCapabilities;
  Found: Boolean;
begin
  if not ConnectService then
    Fail('the print service does not run');
  if Client.ListPrinters(Text) <> ErrorNone then
    Fail('the print service does not answer');
  Found := False;
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
  begin
    Fields := Lines[Index].Split([#9]);
    if (Length(Fields) < 4) or (Fields[2] <> 'usb-ipp') then
      Continue;
    Device := Fields[0];
    if ReadCapabilities(Capabilities) then
    begin
      WriteLn(Device, '  ', Capabilities.MakeAndModel, '  ', Fields[1]);
      Found := True;
    end;
  end;
  if not Found then
    WriteLn('no scanners on USB (a network scanner: scan -u http://host/eSCL)');
end;

procedure ShowCapabilities;
var
  Capabilities: TScanCapabilities;
  Index: LongInt;
  Text: string;
begin
  if not ReadCapabilities(Capabilities) then
    Fail('the scanner does not answer ScannerCapabilities');
  WriteLn('scanner      ', Capabilities.MakeAndModel);
  Text := '';
  if Capabilities.HasPlaten then
    Text := 'flatbed ';
  if Capabilities.HasFeeder then
    Text := Text + 'feeder';
  WriteLn('sources      ', Trim(Text));
  WriteLn(Format('size         %.2f x %.2f in', [Capabilities.MaximumWidth / 300, Capabilities.MaximumHeight / 300]));
  WriteLn('colour modes ', string.Join(' ', Capabilities.ColorModes));
  WriteLn('formats      ', string.Join(' ', Capabilities.Formats));
  Text := '';
  for Index := 0 to High(Capabilities.Resolutions) do
    Text := Text + IntToStr(Capabilities.Resolutions[Index]) + ' ';
  WriteLn('resolutions  ', Trim(Text), ' dpi');
end;

procedure WriteFile(const Path: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Length(Data) > 0 then
      Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end;

function PagePath(Page: LongInt): string;
begin
  if Page = 1 then
    Result := OutputPath
  else
    Result := ChangeFileExt(OutputPath, '') + '-' + IntToStr(Page) + ExtractFileExt(OutputPath);
end;

procedure RunScan;
var
  Capabilities: TScanCapabilities;
  Settings: TScanSettings;
  Status, HttpStatus, Attempt: LongInt;
  ResponseType, Location, JobPath, Wanted: string;
  Response: TBytes;
  Pages: TScannedPages;
  Image: TImage;
  Index: LongInt;
begin
  if not ReadCapabilities(Capabilities) then
    Fail('the scanner does not answer ScannerCapabilities');
  if OutputFormat = 'pdf' then
    Wanted := 'application/pdf'
  else if OutputFormat = 'jpeg' then
    Wanted := 'image/jpeg'
  else
    Wanted := 'image/png';
  Settings := ChooseScanSettings(Capabilities, Resolution, Mode, Wanted);
  Status := Exchange('POST', Root + '/ScanJobs', 'text/xml', ScanSettingsXml(Settings), HttpStatus, ResponseType,
    Location, Response);
  if (Status <> ErrorNone) or (HttpStatus <> 201) or (Location = '') then
    Fail(Format('the scanner took no job (error %d, HTTP %d)', [Status, HttpStatus]));
  JobPath := LocationPath(Location);
  Pages := nil;
  Attempt := 0;
  repeat
    Status := Exchange('GET', JobPath + '/NextDocument', '', '', HttpStatus, ResponseType, Location, Response);
    if Status <> ErrorNone then
      Fail(Format('the scan failed (error %d)', [Status]));
    if HttpStatus = 503 then
    begin
      { Still scanning. }
      Inc(Attempt);
      if Attempt > 60 then
        Fail('the scanner stays busy');
      Sleep(1000);
      Continue;
    end;
    if HttpStatus <> 200 then
      Break;
    Insert(Response, Pages, Length(Pages));
  until False;
  Exchange('DELETE', JobPath, '', '', HttpStatus, ResponseType, Location, Response);
  if Length(Pages) = 0 then
    Fail('the scanner gave no page');
  if Settings.Format = Wanted then
  begin
    { As the scanner made it. }
    for Index := 0 to High(Pages) do
      WriteFile(PagePath(Index + 1), Pages[Index]);
  end
  else if OutputFormat = 'pdf' then
    WriteFile(OutputPath, JpegPagesToPdf(Pages, Settings.Resolution))
  else
    for Index := 0 to High(Pages) do
    begin
      Image := LoadImage(Pages[Index]);
      if Image = nil then
        Fail('a page the scanner gave cannot be read');
      try
        if OutputFormat = 'jpeg' then
          WriteFile(PagePath(Index + 1), EncodeImage(Image, ImageFormatJpeg, 90))
        else
          WriteFile(PagePath(Index + 1), EncodeImage(Image, ImageFormatPng));
      finally
        Image.Free;
      end;
    end;
  WriteLn(Format('scanned %d page(s) at %d dpi %s as %s: %s', [Length(Pages), Settings.Resolution, Settings.ColorMode,
    Settings.Format, OutputPath]));
end;

var
  Index: LongInt;
  Command, Argument: string;
  Parsed: TPrinterUri;

begin
  Client := nil;
  Device := '';
  Uri := '';
  OutputPath := '';
  Mode := 'color';
  OutputFormat := '';
  Resolution := 300;
  Command := 'scan';
  Index := 1;
  if ParamStr(1) = 'discover' then
  begin
    Discover;
    Halt(0);
  end;
  if (ParamCount >= 1) and ((ParamStr(1) = 'devices') or (ParamStr(1) = 'caps')) then
  begin
    Command := ParamStr(1);
    Index := 2;
  end;
  while Index <= ParamCount do
  begin
    Argument := ParamStr(Index);
    if Index = ParamCount then
      Usage;
    Inc(Index);
    if Argument = '-d' then
      Device := ParamStr(Index)
    else if Argument = '-u' then
      Uri := ParamStr(Index)
    else if Argument = '-r' then
      Resolution := StrToIntDef(ParamStr(Index), 300)
    else if Argument = '-m' then
      Mode := ParamStr(Index)
    else if Argument = '-f' then
      OutputFormat := LowerCase(ParamStr(Index))
    else if Argument = '-o' then
      OutputPath := ParamStr(Index)
    else
      Usage;
    Inc(Index);
  end;
  Root := '/eSCL';
  if (Uri <> '') and ParsePrinterUri(Uri, Parsed) and (Parsed.Path <> '/ipp/print') and (Parsed.Path <> '/') then
    Root := LocationPath(Parsed.Path);
  if OutputFormat = 'jpg' then
    OutputFormat := 'jpeg';
  if OutputFormat = '' then
  begin
    OutputFormat := LowerCase(Copy(ExtractFileExt(OutputPath), 2, MaxInt));
    if OutputFormat = 'jpg' then
      OutputFormat := 'jpeg';
    if (OutputFormat <> 'pdf') and (OutputFormat <> 'jpeg') then
      OutputFormat := 'png';
  end;
  if (OutputFormat <> 'png') and (OutputFormat <> 'jpeg') and (OutputFormat <> 'pdf') then
    Usage;
  if OutputPath = '' then
    if OutputFormat = 'jpeg' then
      OutputPath := 'scan.jpg'
    else
      OutputPath := 'scan.' + OutputFormat;
  if Command = 'devices' then
    ListDevices
  else if Command = 'caps' then
    ShowCapabilities
  else
    RunScan;
  Client.Free;
end.
