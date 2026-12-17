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
  Checking the certificates a server sent (RFC 5280 section 6, as TLS
  clients apply it):

  1. The server's own certificate (the first) must be valid at the
     given time, have no unknown critical extension and, where it says,
     be for digital signatures and TLS servers (key usage, extended key
     usage).
  2. A path is built from it to a trust anchor: each step goes to a
     certificate whose subject is the issuer of the one before and whose
     key verifies its signature - an anchor first, else one of the
     certificates the server sent (in any order; several candidates are
     tried in turn, for cross-signed authorities). A certificate the
     server sent that is itself an anchor ends the path. Each issuer on
     the way must be an authority (basic constraints), may sign
     certificates (key usage), must be valid at the time, must allow
     the path below it (path length) and, if it restricts the extended
     key usage, must allow TLS servers. At most 8 issuers, and at most
     MaximumSignatureChecks signatures checked in all: certificates
     that all name the same issuer and share a key would otherwise
     make the search try every order of them (63 certificates, 8 deep:
     some 10^14 checks), so a server could stall its client.
  3. The name constraints of every authority on a path (anchors
     included) hold for every certificate below it (Tls.NameConstraints;
     a self-issued intermediate is not checked, as RFC 5280 section
     6.1.3 says). A path that breaks them is given up and the search
     goes on.
  4. The server's certificate must be for the host name (Tls.HostNames).

  The path found is handed back, the server's certificate first and the
  anchor last, for the revocation check (Tls.Ocsp needs the issuer).

  When no path exists the most telling reason found on the way is given
  (an expired issuer, a bad signature...), else "unknown issuer".
}
unit Tls.CertificateChains;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Tls.Certificates,
  Tls.TrustStore;

const
  MaximumChainDepth = 8;
  { Signatures checked while looking for a path, all tries together. }
  MaximumSignatureChecks = 100;

type
  TChainCheck = record
    { The certificates the server sent, its own first. }
    Presented: ^PTlsCertificate;
    PresentedCount: Integer;
    Anchors: PTlsTrustStore;
    { Unix seconds. }
    Time: Int64;
    { Empty: the name is not checked. }
    HostName: string;
    { A client's certificate (a TLS server checks it): extended key
      usage must allow clientAuth instead of serverAuth. }
    ForClient: Boolean;
  end;

  TChainResult = record
    Error: LongInt;
    { The certificate the error is about (for messages), or nil. }
    Culprit: PTlsCertificate;
    { The path when Error is TlsErrorNone: the server's certificate
      first, the anchor last (the server's certificate alone when it is
      an anchor itself). }
    Path: array of PTlsCertificate;
  end;

function VerifyCertificateChain(constref Check: TChainCheck): TChainResult;

implementation

uses
  Tls.ByteBuffers,
  Tls.Errors,
  Tls.HostNames,
  Tls.NameConstraints,
  Tls.Signatures;

type
  TSearch = record
    Check: TChainCheck;
    { Which presented certificates are on the path being tried. }
    Used: array[0..63] of Boolean;
    { The path being tried: Path[0] is the server's certificate. }
    Path: array[0..MaximumChainDepth + 1] of PTlsCertificate;
    PathLength: Integer;
    BestError: LongInt;
    BestCulprit: PTlsCertificate;
    SignatureChecks: Integer;
  end;

procedure NoteFailure(var Search: TSearch; Error: LongInt; Culprit: PTlsCertificate);
begin
  { The first specific reason is kept; "unknown issuer" is the default. }
  if Search.BestError = TlsErrorCertificateUnknownIssuer then
  begin
    Search.BestError := Error;
    Search.BestCulprit := Culprit;
  end;
end;

function ValidityError(constref Certificate: TTlsCertificate; Time: Int64): LongInt;
begin
  if Time < Certificate.NotBefore then
    Result := TlsErrorCertificateNotYetValid
  else if Time > Certificate.NotAfter then
    Result := TlsErrorCertificateExpired
  else
    Result := TlsErrorNone;
end;

function SignatureError(Check: TSignatureCheck): LongInt;
begin
  if Check = SignatureValid then
    Result := TlsErrorNone
  else if Check = SignatureUnsupported then
    Result := TlsErrorCertificateUnsupported
  else
    Result := TlsErrorCertificateBadSignature;
end;

{ What an intermediate must be to issue Below, Depth intermediates
  above the server's certificate. }
function AllowsPurpose(constref Certificate: TTlsCertificate; ForClient: Boolean): Boolean;
begin
  if ForClient then
    Result := Certificate.AllowsClientAuthentication
  else
    Result := Certificate.AllowsServerAuthentication;
end;

function IssuerError(constref Issuer: TTlsCertificate; Depth: Integer; Time: Int64; ForClient: Boolean): LongInt;
begin
  if Issuer.HasUnsupportedCriticalExtension then
    Exit(TlsErrorCertificateUnsupported);
  if not Issuer.HasBasicConstraints or not Issuer.IsAuthority then
    Exit(TlsErrorCertificateNotAuthority);
  if Issuer.HasKeyUsage and ((Issuer.KeyUsage and KeyUsageKeyCertificateSign) = 0) then
    Exit(TlsErrorCertificateNotAuthority);
  if (Issuer.PathLengthLimit >= 0) and (Depth > Issuer.PathLengthLimit) then
    Exit(TlsErrorCertificateChainTooLong);
  if Issuer.HasExtendedKeyUsage and not AllowsPurpose(Issuer, ForClient) then
    Exit(TlsErrorCertificateUsage);
  Result := ValidityError(Issuer, Time);
end;

{ Anchors are trusted as they are; only their validity and any path
  length they set are applied. }
function AnchorError(constref Anchor: TTlsCertificate; Depth: Integer; Time: Int64): LongInt;
begin
  if Anchor.HasBasicConstraints and (Anchor.PathLengthLimit >= 0) and (Depth > Anchor.PathLengthLimit) then
    Exit(TlsErrorCertificateChainTooLong);
  Result := ValidityError(Anchor, Time);
end;

function IsSelfIssued(constref Certificate: TTlsCertificate): Boolean;
begin
  Result := ByteRangesEqual(Certificate.Subject, Certificate.Issuer);
end;

{ The name constraints of every authority on the path, over the
  certificates below it. }
function PathConstraintsHold(var Search: TSearch): Boolean;
var
  AuthorityIndex, SubjectIndex: Integer;
  Authority, Subject: PTlsCertificate;
  Error: LongInt;
begin
  for AuthorityIndex := 1 to Search.PathLength - 1 do
  begin
    Authority := Search.Path[AuthorityIndex];
    if not Authority^.HasNameConstraints then
      Continue;
    for SubjectIndex := 0 to AuthorityIndex - 1 do
    begin
      Subject := Search.Path[SubjectIndex];
      if (SubjectIndex > 0) and IsSelfIssued(Subject^) then
        Continue;
      Error := CheckNameConstraints(Authority^, Subject^);
      if Error <> TlsErrorNone then
      begin
        NoteFailure(Search, Error, Subject);
        Exit(False);
      end;
    end;
  end;
  Result := True;
end;

{ The path ends at Anchor (at position Depth + 1, or Depth when the
  last certificate is itself trusted). }
function CompletePath(var Search: TSearch; Anchor: PTlsCertificate; Position: Integer): Boolean;
begin
  Search.Path[Position] := Anchor;
  Search.PathLength := Position + 1;
  Result := PathConstraintsHold(Search);
end;

{ Issuer's key over Subject's signature, counted against the search's
  budget; False with the error noted once the budget is spent. }
function CheckSignature(var Search: TSearch; constref Issuer, Subject: TTlsCertificate; out Error: LongInt): Boolean;
begin
  if Search.SignatureChecks >= MaximumSignatureChecks then
  begin
    Error := TlsErrorCertificateChainTooLong;
    Exit(False);
  end;
  Inc(Search.SignatureChecks);
  Error := SignatureError(CheckCertificateSignature(Issuer, Subject));
  Result := Error = TlsErrorNone;
end;

{ The budget is spent: the search ends without a path. }
function GiveUp(var Search: TSearch; Current: PTlsCertificate): Boolean;
begin
  Search.BestError := TlsErrorCertificateChainTooLong;
  Search.BestCulprit := Current;
  Result := False;
end;

function FindPath(var Search: TSearch; Current: PTlsCertificate; Depth: Integer): Boolean;
var
  Index: Integer;
  Candidate: PTlsCertificate;
  Error: LongInt;
begin
  Search.Path[Depth] := Current;
  if StoreContainsCertificate(Search.Check.Anchors, Current^) then
    Exit(CompletePath(Search, Current, Depth));
  if Depth >= MaximumChainDepth then
  begin
    NoteFailure(Search, TlsErrorCertificateChainTooLong, Current);
    Exit(False);
  end;

  { An anchor that issued Current. }
  if Search.Check.Anchors <> nil then
    for Index := 0 to Search.Check.Anchors^.Count - 1 do
    begin
      Candidate := TrustedCertificate(Search.Check.Anchors, Index);
      if not ByteRangesEqual(Candidate^.Subject, Current^.Issuer) then
        Continue;
      if CheckSignature(Search, Candidate^, Current^, Error) then
        Error := AnchorError(Candidate^, Depth, Search.Check.Time)
      else if Search.SignatureChecks >= MaximumSignatureChecks then
        Exit(GiveUp(Search, Current));
      if Error = TlsErrorNone then
      begin
        if CompletePath(Search, Candidate, Depth + 1) then
          Exit(True);
        Continue;
      end;
      NoteFailure(Search, Error, Candidate);
    end;

  { One of the certificates the server sent. }
  for Index := 1 to Search.Check.PresentedCount - 1 do
  begin
    if Search.Used[Index] then
      Continue;
    Candidate := Search.Check.Presented[Index];
    if not ByteRangesEqual(Candidate^.Subject, Current^.Issuer) then
      Continue;
    Error := IssuerError(Candidate^, Depth, Search.Check.Time, Search.Check.ForClient);
    if (Error = TlsErrorNone) and not CheckSignature(Search, Candidate^, Current^, Error) and
      (Search.SignatureChecks >= MaximumSignatureChecks) then
      Exit(GiveUp(Search, Current));
    if Error <> TlsErrorNone then
    begin
      NoteFailure(Search, Error, Candidate);
      Continue;
    end;
    Search.Used[Index] := True;
    if FindPath(Search, Candidate, Depth + 1) then
      Exit(True);
    Search.Used[Index] := False;
  end;

  if Search.BestCulprit = nil then
    Search.BestCulprit := Current;
  Result := False;
end;

function LeafError(constref Leaf: TTlsCertificate; Time: Int64; ForClient: Boolean): LongInt;
begin
  Result := ValidityError(Leaf, Time);
  if Result <> TlsErrorNone then
    Exit;
  if Leaf.HasUnsupportedCriticalExtension then
    Exit(TlsErrorCertificateUnsupported);
  if Leaf.HasKeyUsage and ((Leaf.KeyUsage and KeyUsageDigitalSignature) = 0) then
    Exit(TlsErrorCertificateUsage);
  if Leaf.HasExtendedKeyUsage and not AllowsPurpose(Leaf, ForClient) then
    Exit(TlsErrorCertificateUsage);
end;

function VerifyCertificateChain(constref Check: TChainCheck): TChainResult;
var
  Search: TSearch;
  Leaf: PTlsCertificate;
  Index: Integer;
begin
  Result.Error := TlsErrorNone;
  Result.Culprit := nil;
  Result.Path := nil;
  if (Check.Presented = nil) or (Check.PresentedCount < 1) then
  begin
    Result.Error := TlsErrorCertificateMissing;
    Exit;
  end;
  if Check.PresentedCount > Length(Search.Used) then
  begin
    Result.Error := TlsErrorCertificateChainTooLong;
    Exit;
  end;
  Leaf := Check.Presented[0];
  Result.Culprit := Leaf;
  Result.Error := LeafError(Leaf^, Check.Time, Check.ForClient);
  if Result.Error <> TlsErrorNone then
    Exit;

  Search := Default(TSearch);
  Search.Check := Check;
  Search.BestError := TlsErrorCertificateUnknownIssuer;
  Search.BestCulprit := nil;
  Search.Used[0] := True;
  if not FindPath(Search, Leaf, 0) then
  begin
    Result.Error := Search.BestError;
    Result.Culprit := Search.BestCulprit;
    Exit;
  end;
  SetLength(Result.Path, Search.PathLength);
  for Index := 0 to Search.PathLength - 1 do
    Result.Path[Index] := Search.Path[Index];

  if (Check.HostName <> '') and not CertificateMatchesHost(Leaf^, Check.HostName) then
  begin
    Result.Error := TlsErrorCertificateNameMismatch;
    Result.Culprit := Leaf;
  end;
end;

end.
