# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""The C headers generated from Pascal declarations, and for each the one
place where its C names differ from the naming rule (names.py)."""

GPL_NOTICE = '''\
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
along with this program.  If not, see <https://www.gnu.org/licenses/>.'''

# For headers independent programs compile against (the system's
# interfaces, as the Pascal units they come from carry it).
LINKING_EXCEPTION_NOTICE = GPL_NOTICE + '''

As an additional permission under section 7 of the GNU General Public
License, version 3, this file is covered by the FreePascalOS Platform
Linking Exception, version 1.0: independent applications targeting
FreePascalOS may link with it under terms of their choice. See the
LICENSE.exception file for the exact terms.'''


class Interface:
    """A header made from one Pascal file (with the files it includes): an
    include file is translated whole, a unit up to its implementation.

    renamed    Pascal name -> C name, for constants, types and routines
               whose C name is not the rule's.
    members    'Record.Field' or 'Routine.Parameter' -> (C name or None,
               C type or None): a member's C name, and a C pointer type
               for a pointer-sized field (an address the Pascal side keeps
               as a QWord) or a parameter.
    skipped    Pascal name -> why it is not in the header. Nothing else is
               left out: a declaration that cannot be translated is an
               error until it is skipped here."""

    def __init__(self, name, source, header, summary, constant_prefix, type_prefix, routine_prefix='',
                 stripped_prefixes=(), renamed=None, members=None, skipped=None, notice=GPL_NOTICE):
        self.name = name
        self.source = source
        self.header = header
        self.summary = summary
        self.constant_prefix = constant_prefix
        self.type_prefix = type_prefix
        self.routine_prefix = routine_prefix
        self.stripped_prefixes = stripped_prefixes
        self.renamed = renamed or {}
        self.members = members or {}
        self.skipped = skipped or {}
        self.notice = notice

    @property
    def guard(self):
        return '_' + ''.join(character if character.isalnum() else '_' for character in self.header).upper()


SYSTEM_CALLS = Interface(
    name='system-calls',
    source='shared/Abi.SystemCalls.inc',
    header='freepascalos/abi.h',
    summary='''\
The FreePascalOS system call interface for C: the call numbers, flags,
error codes and record layouts of shared/Abi.SystemCalls.inc (with
Abi.Networking.inc and Abi.EventDescriptors.inc). The calls themselves
are in <freepascalos/syscall.h>, which includes this header.

Names follow the Pascal ones: CallGetTime is FPOS_CALL_GET_TIME,
TAbiFileInformation is struct fpos_file_information and its field
SizeInBytes is size_in_bytes (an Abi prefix is dropped).''',
    constant_prefix='FPOS_',
    type_prefix='fpos_',
    stripped_prefixes=('Abi',),
    renamed={
        # IPv4 and IPv6 written with two capitals.
        'AddressFamilyIPv4': 'FPOS_ADDRESS_FAMILY_IPV4',
        'AddressFamilyIPv6': 'FPOS_ADDRESS_FAMILY_IPV6',
        # The names the C library has used since before these headers
        # were generated.
        'ChangeFieldMode': 'FPOS_CHANGE_MODE',
        'ChangeFieldOwner': 'FPOS_CHANGE_OWNER',
        'ChangeFieldGroup': 'FPOS_CHANGE_GROUP',
        'ChangeFieldModificationTime': 'FPOS_CHANGE_MODIFICATION_TIME',
        'ChangeFieldAccessTime': 'FPOS_CHANGE_ACCESS_TIME',
        'ChangeFieldTimesAreNow': 'FPOS_CHANGE_TIMES_ARE_NOW',
        'ChangeFieldNanoseconds': 'FPOS_CHANGE_NANOSECONDS',
        'PosixClockCpuScheduled': 'FPOS_CLOCK_CPU_SCHEDULED',
        'PosixClockCpuPerThread': 'FPOS_CLOCK_CPU_PER_THREAD',
        'SignalDispositionDefault': 'FPOS_SIGNAL_DEFAULT',
        'SignalDispositionIgnore': 'FPOS_SIGNAL_IGNORE',
        'SignalDispositionHandle': 'FPOS_SIGNAL_HANDLE',
    },
    members={
        # Strings and lists C passes as they are (const where the kernel
        # only reads).
        'TAbiProcessCreation.Path': (None, 'const char *'),
        'TAbiProcessCreation.Arguments': (None, 'char *const *'),
        'TAbiProcessCreation.Environment': (None, 'char *const *'),
        'TAbiProcessCreation.WorkingDirectory': (None, 'const char *'),
        'TAbiProcessCreation.Identity': (None, 'void *'),
        'TAbiProcessCreation.PassedHandles': (None, 'const int64_t *'),
        'TAbiExecution.Path': (None, 'const char *'),
        'TAbiExecution.Arguments': (None, 'char *const *'),
        'TAbiExecution.Environment': (None, 'char *const *'),
        'TAbiExecution.CloseOnExec': (None, 'const int32_t *'),
        # Addresses the Pascal side keeps as QWords.
        'TAbiLocalMessage.BufferAddress': ('buffer', 'const void *'),
        'TAbiLocalMessage.HandlesAddress': ('handles', 'int64_t *'),
        'TAbiLocalMessage.NameAddress': ('name', 'struct fpos_local_socket_name *'),
    },
    notice=LINKING_EXCEPTION_NOTICE,
)

# The example of a library's C interface (make c-header-example-test):
# its names keep the Example prefix, so the C ones need no prefix of
# their own.
EXAMPLE = Interface(
    name='example',
    source='tools/CHeaderTest/ExampleInterface.pas',
    header='example.h',
    summary='''\
The C interface of tools/CHeaderTest/ExampleLibrary, an example of a
Pascal library's flat cdecl interface translated to C.''',
    constant_prefix='',
    type_prefix='',
    routine_prefix='',
)

INTERFACES = {interface.name: interface for interface in (SYSTEM_CALLS, EXAMPLE)}
