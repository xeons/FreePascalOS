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
  Supervisor protection keys on x86-64 (Intel PKS; docs/architecture/
  driver-framework-recovery.md, "Protection keys"). Linux 7.3 has no
  kernel user of PKS (its pkeys are the user pages' PKRU), so this is
  built from Intel's definition (the SDM, volume 3, "Protection Keys"):

    * CPUID.(EAX=7,ECX=0):ECX[31] says the processor has PKS;
    * CR4.PKS (bit 24) turns it on;
    * bits 62:59 of a supervisor page's entry hold its key (as a user
      page's, Linux's _PAGE_BIT_PKEY_BIT0..3);
    * IA32_PKRS (MSR 0x6E1) holds two bits per key for supervisor
      accesses, AD (bit 2k, access disabled) and WD (bit 2k+1, write
      disabled), as PKRU does for user pages (Linux's PKRU_AD_BIT 0x1
      and PKRU_WD_BIT 0x2, two bits per key);
    * a page fault from such a check sets the error code's PK bit
      (bit 5, Linux's X86_PF_PK).

  Here: the kernel's data pages carry ProtectionKeyKernelData, and a
  module's code runs with that key's writes disabled
  (ModuleProtectionKeyRights), so a stray write of the module's into
  the kernel's data faults instead of corrupting it. The kernel's own
  code runs with every right (0). The switches: the recovery points
  (Kernel.RecoveryPoints) give a module's routine its rights and take
  them back, the thunks the loader puts between a module and the
  kernel routines it calls give the kernel's for the call
  (ProtectionKeys.s), and every interrupt and exception gives the
  kernel's and puts back what it interrupted (Kernel.Arch.InterruptEntry).

  Kernel code reached from a module without a thunk (a routine pointer
  the kernel handed it, or a kernel routine run under a module's
  point) still runs with the module's rights; its first write into
  the kernel's data faults, and that fault only gives the kernel's
  rights for the rest of the call (counted: ProtectionKeyFaultsOpened).
  A fault with the module's own code writing is the module's: it goes
  on to the recovery point.
}
unit Kernel.Arch.ProtectionKeys;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

const
  { The key of the kernel's data pages. }
  ProtectionKeyKernelData = 1;
  { IA32_PKRS for a module's code: ProtectionKeyKernelData's WD bit. }
  ModuleProtectionKeyRights = QWord(2) shl (2 * ProtectionKeyKernelData);

type
  { True if Address is a module's code. }
  TModuleCodeQuery = function(Address: QWord): Boolean;

{ CPUID.(EAX=7,ECX=0):ECX[31]. }
function ProtectionKeysSupported: Boolean;
{ CR4.PKS on (the boot processor, before the others start: they copy
  its CR4), the interrupt entry's switch armed; Offset: where the
  thread control block keeps its KernelCalls (ProtectionKeys.s). }
procedure TurnOnProtectionKeys(KernelCallsOffset: QWord);
function ProtectionKeysAreOn: Boolean;
{ IA32_PKRS for the running code (the processor block's copy first). }
procedure SetProtectionKeyRights(Rights: QWord);
function CurrentProtectionKeyRights: QWord;
{ The thunks' common code (ProtectionKeys.s): a thunk loads its
  routine into R11 and jumps here. }
function KernelCallThunkEntry: QWord;
{ Where a thunked kernel routine returns to (counts as the module's
  return address for the recovery points). }
function AddressIsKernelCallReturn(Address: QWord): Boolean;
procedure SetProtectionKeyModuleCodeQuery(Query: TModuleCodeQuery);
{ The page fault's, from kernel mode, with the PK bit: True when it
  gave the kernel's rights to kernel code (the fault is retried); False
  for a module's own write (the recovery point's), or with keys off. }
function HandleProtectionKeyFault(Frame: PTrapFrame): Boolean;
{ Kernel code that faulted for the module's rights and was given the
  kernel's. }
function ProtectionKeyFaultsOpened: QWord;

implementation

uses
  Kernel.Arch.Cpu,
  Runtime.Atomic;

const
  CpuidProtectionKeysForSupervisorBit = LongWord(1) shl 31;
  ControlRegister4ProtectionKeysForSupervisor = QWord(1) shl 24;

var
  ProtectionKeysOn: Byte; external name 'ArchProtectionKeysOn';
  ThreadKernelCallsOffset: QWord; external name 'ArchThreadKernelCallsOffset';
  ModuleCodeQuery: TModuleCodeQuery = nil;
  FaultsOpened: Int64;

procedure ArchSetProtectionKeyRights(Rights: QWord); external name 'ArchSetProtectionKeyRights';
function ArchProtectionKeyRights: QWord; external name 'ArchProtectionKeyRights';
procedure ArchKernelCallThunk; external name 'ArchKernelCallThunk';
procedure ArchKernelCallReturn; external name 'ArchKernelCallReturn';
procedure ArchKernelCallReturnEnd; external name 'ArchKernelCallReturnEnd';

function ProtectionKeysSupported: Boolean;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax < 7 then
    Exit(False);
  ExecuteCpuid(7, 0, Registers);
  Result := (Registers.Ecx and CpuidProtectionKeysForSupervisorBit) <> 0;
end;

procedure TurnOnProtectionKeys(KernelCallsOffset: QWord);
begin
  ThreadKernelCallsOffset := KernelCallsOffset;
  ArchSetProtectionKeyRights(0);
  WriteControlRegister4(ReadControlRegister4 or ControlRegister4ProtectionKeysForSupervisor);
  ProtectionKeysOn := 1;
end;

function ProtectionKeysAreOn: Boolean;
begin
  Result := ProtectionKeysOn <> 0;
end;

procedure SetProtectionKeyRights(Rights: QWord);
begin
  if ProtectionKeysOn <> 0 then
    ArchSetProtectionKeyRights(Rights);
end;

function CurrentProtectionKeyRights: QWord;
begin
  if ProtectionKeysOn = 0 then
    Exit(0);
  Result := ArchProtectionKeyRights;
end;

function KernelCallThunkEntry: QWord;
begin
  Result := QWord(@ArchKernelCallThunk);
end;

function AddressIsKernelCallReturn(Address: QWord): Boolean;
begin
  Result := (Address >= QWord(@ArchKernelCallReturn)) and (Address < QWord(@ArchKernelCallReturnEnd));
end;

procedure SetProtectionKeyModuleCodeQuery(Query: TModuleCodeQuery);
begin
  ModuleCodeQuery := Query;
end;

{ Interrupts disabled, no lock: the interrupt entry's saved rights (the
  quadword below the frame, Kernel.Arch.InterruptEntry) become the
  kernel's, so the retried instruction has them. }
function HandleProtectionKeyFault(Frame: PTrapFrame): Boolean;
var
  Instruction: QWord;
begin
  Result := False;
  if ProtectionKeysOn = 0 then
    Exit;
  Instruction := TrapFrameInstructionPointer(Frame);
  if Assigned(ModuleCodeQuery) and ModuleCodeQuery(Instruction) then
    Exit;
  PQWord(PtrUInt(Frame) - 16)^ := 0;
  ArchSetProtectionKeyRights(0);
  AtomicIncrement(FaultsOpened);
  Result := True;
end;

function ProtectionKeyFaultsOpened: QWord;
begin
  Result := QWord(FaultsOpened);
end;

end.
