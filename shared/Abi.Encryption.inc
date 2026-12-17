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
  Encrypted folders (fscrypt version 2 policies, FileSystem.Encryption):
  the requests of CallEncryptionRequest (Processes.EncryptionCalls).
  Included at the end of Abi.SystemCalls.inc.

  Root adds and removes master keys (one store for the whole system);
  a key is known by its identifier, derived from it. The owner of an
  empty folder (or root) gives it a policy naming a key that is present;
  files and folders made in it get the same policy. Without the key the
  names in such a folder are shown in a no-key form and nothing in it
  can be read, written or created (ErrorAccessDenied).
}

const
  { CallEncryptionRequest operations: (Operation, PathAddress, Address). }
  { Address: a TAbiEncryptionKey (KeySize bytes of Key in); its
    Identifier comes back. Root only. ErrorNoSpace when 32 keys are in. }
  EncryptionAddKey = 1;
  { Address: a key identifier (16 bytes). Root only. ErrorNotFound. }
  EncryptionRemoveKey = 2;
  { Address: a key identifier; returns EncryptionKeyPresent or
    EncryptionKeyAbsent. }
  EncryptionGetKeyStatus = 3;
  { PathAddress: an empty folder; Address: a TAbiEncryptionPolicy. Its
    owner or root. ErrorExists if it has another policy, ErrorDirectoryNotEmpty,
    ErrorAccessDenied if the key is not present, ErrorUnsupported for a
    volume or policy that cannot have it. }
  EncryptionSetPolicy = 4;
  { PathAddress: a folder or file; Address: a TAbiEncryptionPolicy to
    fill. ErrorNotFound if it is not encrypted. }
  EncryptionGetPolicy = 5;

  EncryptionKeyAbsent = 0;
  EncryptionKeyPresent = 1;

  EncryptionKeyIdentifierSize = 16;
  EncryptionMinimumKeySize = 16;
  EncryptionMaximumKeySize = 64;

  EncryptionPolicyVersion2 = 2;
  EncryptionContentsAes256Xts = 1;
  EncryptionNamesAes256Cts = 4;
  { Policy flags: names padded to 4, 8, 16 or 32 bytes. }
  EncryptionPadding4 = 0;
  EncryptionPadding8 = 1;
  EncryptionPadding16 = 2;
  EncryptionPadding32 = 3;

type
  TAbiEncryptionKeyIdentifier = array[0..EncryptionKeyIdentifierSize - 1] of Byte;

  TAbiEncryptionKey = record
    KeySize: LongWord;
    Reserved: LongWord;
    Key: array[0..EncryptionMaximumKeySize - 1] of Byte;
    Identifier: TAbiEncryptionKeyIdentifier;
  end;

  { As Linux's struct fscrypt_policy_v2. }
  TAbiEncryptionPolicy = packed record
    Version: Byte;
    ContentsMode: Byte;
    NamesMode: Byte;
    Flags: Byte;
    LogDataUnitSize: Byte;
    Reserved: array[0..2] of Byte;
    KeyIdentifier: TAbiEncryptionKeyIdentifier;
  end;
