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
  The contents of libsystem.so.

  Compiling this unit compiles every unit of the library; the resulting
  object files are linked into the shared library. Programs use the
  individual units, never this one.
}
unit Sys.Contents;

{$mode objfpc}

interface

uses
  Runtime.Memory,
  BacklightLevels,
  Runtime.Text,
  Runtime.Time,
  Abi.SystemCalls,
  { Until its definitions join Abi.Bluetooth.inc. }
  PendingBluetoothAbi,
  Abi.Graphics,
  Sys.Kernel,
  Sys.Errors,
  Sys.Locks,
  Sys.Memory,
  Sys.Threads,
  Sys.Exceptions,
  Sys.Text,
  Sys.Streams,
  Sys.Files,
  Sys.FileCopies,
  Sys.Environment,
  Sys.ProgramFolders,
  Sys.Processes,
  Sys.Processor,
  Sys.HardwareData,
  Sys.ProcessList,
  Sys.SourceLines,
  Sys.CrashReports,
  Sys.SystemUsage,
  Sys.Processors,
  Sys.SchedulingGroups,
  Sys.MemoryStatus,
  Sys.Encryption,
  Sys.Restrictions,
  Sys.PriorityClasses,
  Sys.Jobs,
  Sys.Debugging,
  Sys.Power,
  Sys.BatteryFigures,
  Sys.ClassDevices,
  Sys.PowerSupplies,
  Sys.RadioSwitches,
  Sys.UsbAccess,
  Sys.Platform,
  Sys.Usb4,
  Sys.Time,
  Sys.BootStart,
  Sys.SafeRemoval,
  Sys.TimeZones,
  Sys.LocalTime,
  Sys.HardwareClockZone,
  Sys.HardwareClock,
  Sys.Keyboard,
  Sys.KeyboardCompositionData,
  Sys.KeyboardLayoutFormat,
  Sys.KeyboardLayoutTables,
  Sys.KeyboardLayoutFiles,
  Sys.FirstBoot,
  Sys.Libraries,
  Sys.Information,
  Sys.FileWatches,
  Sys.Volumes,
  Sys.Disks,
  Sys.FirmwareGuids,
  Sys.BootEntries,
  Sys.FirmwareVariables,
  Sys.LoadOptions,
  Sys.Mounts,
  Sys.MountTable,
  Sys.MountAll,
  Sys.Console,
  Sys.PseudoTerminals,
  SerialLineSettings,
  CharacterColumns,
  DriverRings,
  SensorOrientation,
  Sys.SerialSettingsText,
  Sys.SerialPorts,
  Sys.Cameras,
  Sys.Gamepads,
  Sys.Display,
  Sys.Graphics,
  Sys.Kms,
  Sys.DisplayKms,
  Sys.Objects,
  Sys.Semaphores,
  Sys.NamedObjects,
  Sys.KernelOptions,
  Sys.DriverBootState,
  Sys.ServiceControl,
  Sys.LogEncoding,
  Sys.LogRecords,
  Sys.LogProtocol,
  Sys.Logging,
  Sys.OutputLevels,
  Sys.SystemSettings,
  Sys.Notifications,
  Sys.NotificationThread,
  Sys.Termination,
  Sys.TerminalResizes,
  Sys.EndRequests,
  termio,
  Sys.InternetAddresses,
  Sys.RandomNumbers,
  Sys.DnsNames,
  Sys.DnsMessages,
  Sys.DnsCache,
  Sys.DnsQueries,
  Sys.HostsFile,
  Sys.HostNames,
  Sys.Sockets,
  Sys.LocalSockets,
  Sys.NetworkInterfaces,
  Sys.ConnectionSharing,
  Sys.AddressText,
  Sys.InterfaceText,
  Sys.HostLookup,
  Sys.Wireless,
  Sys.WirelessService,
  Sys.WirelessStatistics,
  Sys.BluetoothService;

implementation

end.
