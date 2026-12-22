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
  Links with the download attribute (HTML Standard 4.6.5, "downloading
  resources"): activating one downloads its URL instead of following
  it, under the name the attribute suggests. As in Firefox, the
  attribute counts only for a URL of the link's own origin over
  http(s) or file (another origin's link is followed, and its response
  decides: an attachment is still downloaded), and never in a frame
  sandboxed without allow-downloads.
}
unit Web.Navigation.DownloadLinks;

{$mode objfpc}
{$H+}

interface

uses
  Url.Records,
  Web.Dom,
  Web.Navigation.Navigables;

{ Whether activating Link (in Source's document, resolved to Target)
  downloads Target. }
function LinkDownloads(Source: TNavigable; Link: TElement; constref Target: TUrlRecord): Boolean;
{ The file name Link's download attribute suggests for Target: the
  attribute's value without folders or characters a file name cannot
  have, else the URL's last segment, else "download". }
function DownloadLinkFileName(Link: TElement; constref Target: TUrlRecord): string;

implementation

uses
  SysUtils,
  Url.Origins,
  Url.PercentEncoding,
  Web.Origins,
  Web.Navigation.FramePolicy;

function LinkDownloads(Source: TNavigable; Link: TElement; constref Target: TUrlRecord): Boolean;
var
  Navigable: TNavigable;
begin
  Result := False;
  if (Source = nil) or (Link = nil) or not Link.HasAttribute('download') then
    Exit;
  if (Target.Scheme <> 'http') and (Target.Scheme <> 'https') and (Target.Scheme <> 'file') then
    Exit;
  if Source.ActiveDocument = nil then
    Exit;
  if not SameOrigin(DocumentOrigin(Source.ActiveDocument), OriginOfUrl(Target)) then
    Exit;
  Navigable := Source;
  while Navigable <> nil do
  begin
    if Navigable.Sandboxed and not (AllowDownloads in Navigable.Allowances) then
      Exit;
    Navigable := Navigable.Parent;
  end;
  Result := True;
end;

function CleanFileName(const Name: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Name) do
    if Name[Index] in ['/', '\', ':', '*', '?', '"', '<', '>', '|', #0..#31] then
      Result := Result + '_'
    else
      Result := Result + Name[Index];
  Result := Trim(Result);
  if (Result = '.') or (Result = '..') then
    Result := '';
end;

function DownloadLinkFileName(Link: TElement; constref Target: TUrlRecord): string;
var
  Path: string;
begin
  Result := CleanFileName(Link.GetAttribute('download'));
  if Result <> '' then
    Exit;
  Path := Target.Path;
  if (Path <> '') and (Path[Length(Path)] <> '/') then
    Result := CleanFileName(PercentDecode(Copy(Path, LastDelimiter('/', Path) + 1, MaxInt)));
  if Result = '' then
    Result := 'download';
end;

end.
