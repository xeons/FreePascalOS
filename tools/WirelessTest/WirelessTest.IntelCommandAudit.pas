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
  The audit of the Intel driver's firmware interface against iwlwifi for
  the AX210's firmware 89 (iwlwifi-ty-a0-gf-a0-89.ucode, MLD API): one
  row for every command the driver sends and every notification or
  answer it reads (docs/architecture/intel-wireless-commands.md lists
  them with their status). For each row:
    the group and command id are iwlwifi's (IwlValue_ from its headers);
    the version firmware 89 lists in its command-version table (or
      iwlwifi's default when it lists none) is one the driver encodes or
      decodes (Lowest..Highest);
    a layout check (WirelessTest.IntelCommandLayouts) compares the
      encoder's length and fields with iwlwifi's struct for that version.
  And the driver's sources are read: every Send / SendCommand /
  SendCommandBuffer / SendWithStatus / SendTable / ArmWait call and every
  command the notification dispatcher handles must name a row here, so a
  command added without a layout check fails the test, as does a row no
  call uses any more.
}
unit WirelessTest.IntelCommandAudit;

{$mode objfpc}{$H+}

interface

procedure TestIntelCommandAudit(const FirmwareFolder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.LegacyCommands,
  IntelWireless.AccessPointCommands,
  IntelWireless.DeviceCommands,
  IntelWireless.FirmwareFile,
  WirelessTest.IntelCommandLayouts;

{$i WirelessTest.IntelLayouts.inc}

type
  { Sent: a host command. Read: a notification or a command's answer
    the driver parses. Transmitted: TX_CMD, through the data queues. }
  TAuditUse = (AuditSent, AuditRead, AuditTransmitted, AuditAnswer);

  TAuditEntry = record
    Use: TAuditUse;
    GroupName, CommandName: string;
    Group, Command: Byte;
    IwlGroup, IwlCommand: Int64;
    Name: string;
    { The version iwlwifi assumes when the firmware lists none, and the
      versions the driver handles. Any: 0..99 (the same struct at every
      version iwlwifi knows). }
    Default, Lowest, Highest: Integer;
    Layout: procedure;
  end;

const
  Any = 99;
  AuditTable: array[0..78] of TAuditEntry = (
    { Bring-up. }
    (Use: AuditSent; GroupName: 'GroupSystem'; CommandName: 'CommandInitExtendedConfig'; Group: GroupSystem;
      Command: CommandInitExtendedConfig; IwlGroup: IwlValue_SYSTEM_GROUP; IwlCommand: IwlValue_INIT_EXTENDED_CFG_CMD;
      Name: 'INIT_EXTENDED_CFG_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckInitExtendedConfig),
    (Use: AuditSent; GroupName: 'GroupRegulatory'; CommandName: 'CommandNvmAccessComplete'; Group: GroupRegulatory;
      Command: CommandNvmAccessComplete; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP;
      IwlCommand: IwlValue_NVM_ACCESS_COMPLETE; Name: 'NVM_ACCESS_COMPLETE'; Default: 0; Lowest: 0; Highest: Any;
      Layout: @CheckZeroLongCommands),
    (Use: AuditSent; GroupName: 'GroupRegulatory'; CommandName: 'CommandNvmGetInfo'; Group: GroupRegulatory;
      Command: CommandNvmGetInfo; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP; IwlCommand: IwlValue_NVM_GET_INFO;
      Name: 'NVM_GET_INFO'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckZeroLongCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandTxAntennaConfiguration'; Group: GroupLong;
      Command: CommandTxAntennaConfiguration; IwlGroup: IwlValue_LONG_GROUP;
      IwlCommand: IwlValue_TX_ANT_CONFIGURATION_CMD; Name: 'TX_ANT_CONFIGURATION_CMD'; Default: 0; Lowest: 0;
      Highest: Any; Layout: @CheckTxAntenna),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandBtConfig'; Group: GroupLong;
      Command: CommandBtConfig; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_BT_CONFIG; Name: 'BT_CONFIG';
      Default: 0; Lowest: 0; Highest: Any; Layout: @CheckBtConfig),
    (Use: AuditSent; GroupName: 'GroupSystem'; CommandName: 'CommandSocConfiguration'; Group: GroupSystem;
      Command: CommandSocConfiguration; IwlGroup: IwlValue_SYSTEM_GROUP; IwlCommand: IwlValue_SOC_CONFIGURATION_CMD;
      Name: 'SOC_CONFIGURATION_CMD'; Default: 1; Lowest: 1; Highest: 2; Layout: @CheckSocConfiguration),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandDqaEnable'; Group: GroupDataPath;
      Command: CommandDqaEnable; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_DQA_ENABLE_CMD;
      Name: 'DQA_ENABLE_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckZeroLongCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandPowerTable'; Group: GroupLong;
      Command: CommandPowerTable; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_POWER_TABLE_CMD;
      Name: 'POWER_TABLE_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckDevicePower),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandMccUpdate'; Group: GroupLong;
      Command: CommandMccUpdate; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_MCC_UPDATE_CMD;
      Name: 'MCC_UPDATE_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckMccUpdate),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandScanConfig'; Group: GroupLong;
      Command: CommandScanConfig; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_SCAN_CFG_CMD;
      Name: 'SCAN_CFG_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckScanConfig),
    { Platform power and regulatory switches. }
    (Use: AuditSent; GroupName: 'GroupRegulatory'; CommandName: 'CommandLariConfigChange'; Group: GroupRegulatory;
      Command: CommandLariConfigChange; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP;
      IwlCommand: IwlValue_LARI_CONFIG_CHANGE; Name: 'LARI_CONFIG_CHANGE'; Default: 1; Lowest: 1; Highest: 12;
      Layout: @CheckPlatformPower),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandReduceTxPower'; Group: GroupLong;
      Command: CommandReduceTxPower; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_REDUCE_TX_POWER_CMD;
      Name: 'REDUCE_TX_POWER_CMD'; Default: 3; Lowest: 3; Highest: 10; Layout: @CheckPlatformPower),
    (Use: AuditSent; GroupName: 'GroupPhyOperations'; CommandName: 'CommandPerChainLimitOffset';
      Group: GroupPhyOperations; Command: CommandPerChainLimitOffset; IwlGroup: IwlValue_PHY_OPS_GROUP;
      IwlCommand: IwlValue_PER_CHAIN_LIMIT_OFFSET_CMD; Name: 'PER_CHAIN_LIMIT_OFFSET_CMD'; Default: 0; Lowest: 0;
      Highest: 5; Layout: @CheckPlatformPower),
    (Use: AuditSent; GroupName: 'GroupPhyOperations'; CommandName: 'CommandPerPlatformAntennaGain';
      Group: GroupPhyOperations; Command: CommandPerPlatformAntennaGain; IwlGroup: IwlValue_PHY_OPS_GROUP;
      IwlCommand: IwlValue_PER_PLATFORM_ANT_GAIN_CMD; Name: 'PER_PLATFORM_ANT_GAIN_CMD'; Default: 1; Lowest: 1;
      Highest: 5; Layout: @CheckPlatformPower),
    (Use: AuditSent; GroupName: 'GroupRegulatory'; CommandName: 'CommandTasConfig'; Group: GroupRegulatory;
      Command: CommandTasConfig; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP; IwlCommand: IwlValue_TAS_CONFIG;
      Name: 'TAS_CONFIG'; Default: 0; Lowest: 0; Highest: 5; Layout: @CheckPlatformPower),
    { Scan. }
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandScanRequest'; Group: GroupLong;
      Command: CommandScanRequest; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_SCAN_REQ_UMAC;
      Name: 'SCAN_REQ_UMAC'; Default: 17; Lowest: 14; Highest: 17; Layout: @CheckScanRequest),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandScanAbort'; Group: GroupLong;
      Command: CommandScanAbort; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_SCAN_ABORT_UMAC;
      Name: 'SCAN_ABORT_UMAC'; Default: 1; Lowest: 1; Highest: 1; Layout: @CheckScanAbort),
    { Join, association, keys, rates, queues, power. }
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandPhyContext'; Group: GroupLong;
      Command: CommandPhyContext; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_PHY_CONTEXT_CMD;
      Name: 'PHY_CONTEXT_CMD'; Default: 1; Lowest: 1; Highest: 4; Layout: @CheckPhyContext),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandRlcConfig'; Group: GroupDataPath;
      Command: CommandRlcConfig; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_RLC_CONFIG_CMD;
      Name: 'RLC_CONFIG_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckRlcConfig),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandMacConfig';
      Group: GroupMacConfiguration; Command: CommandMacConfig; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_MAC_CONFIG_CMD; Name: 'MAC_CONFIG_CMD'; Default: 1; Lowest: 1; Highest: 3;
      Layout: @CheckMacConfig),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandLinkConfig';
      Group: GroupMacConfiguration; Command: CommandLinkConfig; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_LINK_CONFIG_CMD; Name: 'LINK_CONFIG_CMD'; Default: 1; Lowest: 1; Highest: 4;
      Layout: @CheckLinkConfig),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandStaConfig';
      Group: GroupMacConfiguration; Command: CommandStaConfig; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_STA_CONFIG_CMD; Name: 'STA_CONFIG_CMD'; Default: 0; Lowest: 0; Highest: 1;
      Layout: @CheckStaConfig),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandStaRemove';
      Group: GroupMacConfiguration; Command: CommandStaRemove; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_STA_REMOVE_CMD; Name: 'STA_REMOVE_CMD'; Default: 1; Lowest: 1; Highest: 1;
      Layout: @CheckStaRemove),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandTransmitPathFlush'; Group: GroupLong;
      Command: CommandTransmitPathFlush; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_TXPATH_FLUSH;
      Name: 'TXPATH_FLUSH'; Default: 1; Lowest: 1; Highest: 2; Layout: @CheckTransmitPathFlush),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandSessionProtection';
      Group: GroupMacConfiguration; Command: CommandSessionProtection; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_SESSION_PROTECTION_CMD; Name: 'SESSION_PROTECTION_CMD'; Default: 1; Lowest: 1; Highest: 2;
      Layout: @CheckSessionProtection),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandScdQueueConfig'; Group: GroupDataPath;
      Command: CommandScdQueueConfig; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_SCD_QUEUE_CONFIG_CMD;
      Name: 'SCD_QUEUE_CONFIG_CMD'; Default: 3; Lowest: 3; Highest: 3; Layout: @CheckQueueConfig),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandTlcConfig'; Group: GroupDataPath;
      Command: CommandTlcConfig; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_TLC_MNG_CONFIG_CMD;
      Name: 'TLC_MNG_CONFIG_CMD'; Default: 0; Lowest: 0; Highest: 4; Layout: @CheckTlcConfig),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandSecurityKey'; Group: GroupDataPath;
      Command: CommandSecurityKey; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_SEC_KEY_CMD;
      Name: 'SEC_KEY_CMD'; Default: 1; Lowest: 1; Highest: 1; Layout: @CheckSecurityKey),
    (Use: AuditSent; GroupName: 'GroupDataPath'; CommandName: 'CommandRxBaidAllocation'; Group: GroupDataPath;
      Command: CommandRxBaidAllocation; IwlGroup: IwlValue_DATA_PATH_GROUP;
      IwlCommand: IwlValue_RX_BAID_ALLOCATION_CONFIG_CMD; Name: 'RX_BAID_ALLOCATION_CONFIG_CMD'; Default: 1;
      Lowest: 1; Highest: 2; Layout: @CheckBaid),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandMacPowerTable'; Group: GroupLong;
      Command: CommandMacPowerTable; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_MAC_PM_POWER_TABLE;
      Name: 'MAC_PM_POWER_TABLE'; Default: 1; Lowest: 1; Highest: 2; Layout: @CheckMacPower),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandBeaconFiltering'; Group: GroupLong;
      Command: CommandBeaconFiltering; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_REPLY_BEACON_FILTERING_CMD;
      Name: 'REPLY_BEACON_FILTERING_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckBeaconFiltering),
    (Use: AuditTransmitted; GroupName: 'GroupLong'; CommandName: 'CommandTransmit'; Group: GroupLong;
      Command: CommandTransmit; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_TX_CMD; Name: 'TX_CMD';
      Default: 0; Lowest: 10; Highest: 10; Layout: @CheckTransmit),
    { Access point and P2P. }
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandAuxStation';
      Group: GroupMacConfiguration; Command: CommandAuxStation; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_AUX_STA_CMD; Name: 'AUX_STA_CMD'; Default: 0; Lowest: 0; Highest: Any;
      Layout: @CheckAuxStation),
    (Use: AuditSent; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandRemainOnChannel';
      Group: GroupMacConfiguration; Command: CommandRemainOnChannel; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_ROC_CMD; Name: 'ROC_CMD'; Default: 0; Lowest: 3; Highest: 6; Layout: @CheckRemainOnChannel),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandBeaconTemplate'; Group: GroupLong;
      Command: CommandBeaconTemplate; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_BEACON_TEMPLATE_CMD;
      Name: 'BEACON_TEMPLATE_CMD'; Default: 10; Lowest: 10; Highest: 14; Layout: @CheckBeaconTemplate),
    { Suspend (Wake-on-WLAN). }
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandWowlanConfiguration'; Group: GroupLong;
      Command: CommandWowlanConfiguration; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_WOWLAN_CONFIGURATION;
      Name: 'WOWLAN_CONFIGURATION'; Default: 0; Lowest: 6; Highest: 6; Layout: @CheckWakeOnWireless),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandD3Configuration'; Group: GroupLong;
      Command: CommandD3Configuration; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_D3_CONFIG_CMD;
      Name: 'D3_CONFIG_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckWakeOnWireless),
    { Firmware without the MLD API (not used on firmware 89). }
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandMacContext'; Group: GroupLong;
      Command: CommandMacContext; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_MAC_CONTEXT_CMD;
      Name: 'MAC_CONTEXT_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckLegacyStation),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandBindingContext'; Group: GroupLong;
      Command: CommandBindingContext; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_BINDING_CONTEXT_CMD;
      Name: 'BINDING_CONTEXT_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckLegacyStation),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandAddStation'; Group: GroupLong;
      Command: CommandAddStation; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_ADD_STA; Name: 'ADD_STA';
      Default: 0; Lowest: 0; Highest: Any; Layout: @CheckLegacyStation),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandAddStationKey'; Group: GroupLong;
      Command: CommandAddStationKey; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_ADD_STA_KEY;
      Name: 'ADD_STA_KEY'; Default: 2; Lowest: 2; Highest: 3; Layout: @CheckLegacyStation),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandRemoveStation'; Group: GroupLong;
      Command: CommandRemoveStation; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_REMOVE_STA;
      Name: 'REMOVE_STA'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckLegacyStation),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandScdQueueConfigLegacy'; Group: GroupLong;
      Command: CommandScdQueueConfigLegacy; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_SCD_QUEUE_CFG;
      Name: 'SCD_QUEUE_CFG'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckLegacyStation),
    { Notifications. }
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandAlive'; Group: GroupLegacy;
      Command: CommandAlive; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_UCODE_ALIVE_NTFY;
      Name: 'UCODE_ALIVE_NTFY'; Default: 0; Lowest: 6; Highest: 6; Layout: @CheckAlive),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandInitComplete'; Group: GroupLegacy;
      Command: CommandInitComplete; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_INIT_COMPLETE_NOTIF;
      Name: 'INIT_COMPLETE_NOTIF'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckNoPayload),
    (Use: AuditRead; GroupName: 'GroupRegulatory'; CommandName: 'CommandPnvmInitComplete'; Group: GroupRegulatory;
      Command: CommandPnvmInitComplete; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP;
      IwlCommand: IwlValue_PNVM_INIT_COMPLETE_NTFY; Name: 'PNVM_INIT_COMPLETE_NTFY'; Default: 0; Lowest: 0;
      Highest: Any; Layout: @CheckNoPayload),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandError'; Group: GroupLegacy;
      Command: CommandError; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_REPLY_ERROR; Name: 'REPLY_ERROR';
      Default: 0; Lowest: 0; Highest: Any; Layout: @CheckCommandError),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandRxMpdu'; Group: GroupLegacy;
      Command: CommandRxMpdu; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_REPLY_RX_MPDU_CMD;
      Name: 'REPLY_RX_MPDU_CMD'; Default: 0; Lowest: 4; Highest: 5; Layout: @CheckReceiveDescriptor),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandTransmit'; Group: GroupLegacy;
      Command: CommandTransmit; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_TX_CMD;
      Name: 'TX_CMD (response)'; Default: 0; Lowest: 6; Highest: 9; Layout: @CheckTransmitResponse),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandScanComplete'; Group: GroupLegacy;
      Command: CommandScanComplete; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_SCAN_COMPLETE_UMAC;
      Name: 'SCAN_COMPLETE_UMAC'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckScanNotifications),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandScanIterationComplete'; Group: GroupLegacy;
      Command: CommandScanIterationComplete; IwlGroup: IwlValue_LEGACY_GROUP;
      IwlCommand: IwlValue_SCAN_ITERATION_COMPLETE_UMAC; Name: 'SCAN_ITERATION_COMPLETE_UMAC'; Default: 0;
      Lowest: 0; Highest: Any; Layout: @CheckScanNotifications),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandScanStart'; Group: GroupLegacy;
      Command: CommandScanStart; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_SCAN_START_NOTIFICATION_UMAC;
      Name: 'SCAN_START_NOTIFICATION_UMAC'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckScanNotifications),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandMissedBeacons'; Group: GroupLegacy;
      Command: CommandMissedBeacons; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_MISSED_BEACONS_NOTIFICATION;
      Name: 'MISSED_BEACONS_NOTIFICATION'; Default: 0; Lowest: 4; Highest: 5; Layout: @CheckMissedBeacons),
    (Use: AuditRead; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandMissedBeaconsMld';
      Group: GroupMacConfiguration; Command: CommandMissedBeaconsMld; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_MISSED_BEACONS_NOTIF; Name: 'MISSED_BEACONS_NOTIF'; Default: 0; Lowest: 0; Highest: Any;
      Layout: @CheckMissedBeacons),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandMccChubUpdate'; Group: GroupLegacy;
      Command: CommandMccChubUpdate; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_MCC_CHUB_UPDATE_CMD;
      Name: 'MCC_CHUB_UPDATE_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckRegulatoryNotification),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandFrameRelease'; Group: GroupLegacy;
      Command: CommandFrameRelease; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_FRAME_RELEASE;
      Name: 'FRAME_RELEASE'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckFrameRelease),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandBarFrameRelease'; Group: GroupLegacy;
      Command: CommandBarFrameRelease; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_BAR_FRAME_RELEASE;
      Name: 'BAR_FRAME_RELEASE'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckFrameRelease),
    (Use: AuditRead; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandRemainOnChannelNotification';
      Group: GroupMacConfiguration; Command: CommandRemainOnChannelNotification; IwlGroup: IwlValue_MAC_CONF_GROUP;
      IwlCommand: IwlValue_ROC_NOTIF; Name: 'ROC_NOTIF'; Default: 0; Lowest: 0; Highest: 1;
      Layout: @CheckRemainOnChannelNotification),
    (Use: AuditRead; GroupName: 'GroupProtocolOffload'; CommandName: 'CommandWowlanInfo'; Group: GroupProtocolOffload;
      Command: CommandWowlanInfo; IwlGroup: IwlValue_PROT_OFFLOAD_GROUP; IwlCommand: IwlValue_WOWLAN_INFO_NOTIFICATION;
      Name: 'WOWLAN_INFO_NOTIFICATION'; Default: 0; Lowest: 3; Highest: 3; Layout: @CheckWakeInformation),
    { The device's own commands and the notifications iwlmvm acts on (IntelWireless.DeviceCommands,
      IntelWireless.FirmwareEvents). }
    (Use: AuditSent; GroupName: 'GroupSystem'; CommandName: 'CommandSharedMemoryConfig'; Group: GroupSystem;
      Command: CommandSharedMemoryConfig; IwlGroup: IwlValue_SYSTEM_GROUP; IwlCommand: IwlValue_SHARED_MEM_CFG_CMD;
      Name: 'SHARED_MEM_CFG_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckSharedMemoryAnswer),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandSharedMemoryConfigLegacy'; Group: GroupLong;
      Command: CommandSharedMemoryConfigLegacy; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_SHARED_MEM_CFG;
      Name: 'SHARED_MEM_CFG (without EXTEND_SHARED_MEM_CFG)'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckSharedMemoryAnswer),
    (Use: AuditSent; GroupName: 'GroupPhyOperations'; CommandName: 'CommandTemperatureThresholds'; Group: GroupPhyOperations;
      Command: CommandTemperatureThresholds; IwlGroup: IwlValue_PHY_OPS_GROUP; IwlCommand: IwlValue_TEMP_REPORTING_THRESHOLDS_CMD;
      Name: 'TEMP_REPORTING_THRESHOLDS_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckDeviceCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandThermalBackoff'; Group: GroupLong;
      Command: CommandThermalBackoff; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_REPLY_THERMAL_MNG_BACKOFF;
      Name: 'REPLY_THERMAL_MNG_BACKOFF (thermal handling in the driver)'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckZeroLongCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandLeds'; Group: GroupLong;
      Command: CommandLeds; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_LEDS_CMD;
      Name: 'LEDS_CMD'; Default: 2; Lowest: 2; Highest: 2; Layout: @CheckDeviceCommands),
    (Use: AuditSent; GroupName: 'GroupPhyOperations'; CommandName: 'CommandApTxPowerConstraints'; Group: GroupPhyOperations;
      Command: CommandApTxPowerConstraints; IwlGroup: IwlValue_PHY_OPS_GROUP; IwlCommand: IwlValue_AP_TX_POWER_CONSTRAINTS_CMD;
      Name: 'AP_TX_POWER_CONSTRAINTS_CMD'; Default: 1; Lowest: 1; Highest: 1; Layout: @CheckDeviceCommands),
    (Use: AuditSent; GroupName: 'GroupSystem'; CommandName: 'CommandSystemStatistics'; Group: GroupSystem;
      Command: CommandSystemStatistics; IwlGroup: IwlValue_SYSTEM_GROUP; IwlCommand: IwlValue_SYSTEM_STATISTICS_CMD;
      Name: 'SYSTEM_STATISTICS_CMD'; Default: 1; Lowest: 1; Highest: 1; Layout: @CheckDeviceCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandMulticastFilter'; Group: GroupLong;
      Command: CommandMulticastFilter; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_MCAST_FILTER_CMD;
      Name: 'MCAST_FILTER_CMD'; Default: 1; Lowest: 1; Highest: 1; Layout: @CheckDeviceCommands),
    (Use: AuditSent; GroupName: 'GroupLong'; CommandName: 'CommandEcho'; Group: GroupLong;
      Command: CommandEcho; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_ECHO_CMD;
      Name: 'ECHO_CMD'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckEcho),
    (Use: AuditRead; GroupName: 'GroupSystem'; CommandName: 'NotificationSystemStatisticsEnd'; Group: GroupSystem;
      Command: NotificationSystemStatisticsEnd; IwlGroup: IwlValue_SYSTEM_GROUP; IwlCommand: IwlValue_SYSTEM_STATISTICS_END_NOTIF;
      Name: 'SYSTEM_STATISTICS_END_NOTIF'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckStatisticsEnd),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandBaNotification'; Group: GroupLegacy;
      Command: CommandBaNotification; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_BA_NOTIF;
      Name: 'BA_NOTIF (compressed)'; Default: 0; Lowest: 5; Highest: 7; Layout: @CheckFirmwareEvents),
    (Use: AuditRead; GroupName: 'GroupLegacy'; CommandName: 'CommandDtsMeasurement'; Group: GroupLegacy;
      Command: CommandDtsMeasurement; IwlGroup: IwlValue_LEGACY_GROUP; IwlCommand: IwlValue_DTS_MEASUREMENT_NOTIFICATION;
      Name: 'DTS_MEASUREMENT_NOTIFICATION'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckFirmwareEvents),
    (Use: AuditRead; GroupName: 'GroupPhyOperations'; CommandName: 'CommandTemperatureNotification'; Group: GroupPhyOperations;
      Command: CommandTemperatureNotification; IwlGroup: IwlValue_PHY_OPS_GROUP; IwlCommand: IwlValue_DTS_MEASUREMENT_NOTIF_WIDE;
      Name: 'DTS_MEASUREMENT_NOTIF_WIDE'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckFirmwareEvents),
    (Use: AuditRead; GroupName: 'GroupPhyOperations'; CommandName: 'CommandCtKillNotification'; Group: GroupPhyOperations;
      Command: CommandCtKillNotification; IwlGroup: IwlValue_PHY_OPS_GROUP; IwlCommand: IwlValue_CT_KILL_NOTIFICATION;
      Name: 'CT_KILL_NOTIFICATION'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckFirmwareEvents),
    (Use: AuditRead; GroupName: 'GroupMacConfiguration'; CommandName: 'CommandSessionProtectionNotification'; Group: GroupMacConfiguration;
      Command: CommandSessionProtectionNotification; IwlGroup: IwlValue_MAC_CONF_GROUP; IwlCommand: IwlValue_SESSION_PROTECTION_NOTIF;
      Name: 'SESSION_PROTECTION_NOTIF'; Default: 0; Lowest: 2; Highest: 3; Layout: @CheckFirmwareEvents),
    (Use: AuditRead; GroupName: 'GroupDataPath'; CommandName: 'CommandTlcUpdateNotification'; Group: GroupDataPath;
      Command: CommandTlcUpdateNotification; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_TLC_MNG_UPDATE_NOTIF;
      Name: 'TLC_MNG_UPDATE_NOTIF'; Default: 0; Lowest: 2; Highest: 4; Layout: @CheckFirmwareEvents),
    { Answers read (their version is the command's notification version). }
    (Use: AuditAnswer; GroupName: 'GroupRegulatory'; CommandName: 'CommandNvmGetInfo'; Group: GroupRegulatory;
      Command: CommandNvmGetInfo; IwlGroup: IwlValue_REGULATORY_AND_NVM_GROUP; IwlCommand: IwlValue_NVM_GET_INFO;
      Name: 'NVM_GET_INFO (answer)'; Default: 0; Lowest: 4; Highest: 4; Layout: @CheckNvmAnswer),
    (Use: AuditAnswer; GroupName: 'GroupLong'; CommandName: 'CommandMccUpdate'; Group: GroupLong;
      Command: CommandMccUpdate; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_MCC_UPDATE_CMD;
      Name: 'MCC_UPDATE_CMD (answer)'; Default: 0; Lowest: 3; Highest: 8; Layout: @CheckMccAnswer),
    (Use: AuditAnswer; GroupName: 'GroupLong'; CommandName: 'CommandTransmitPathFlush'; Group: GroupLong;
      Command: CommandTransmitPathFlush; IwlGroup: IwlValue_LONG_GROUP; IwlCommand: IwlValue_TXPATH_FLUSH;
      Name: 'TXPATH_FLUSH (answer)'; Default: 0; Lowest: 0; Highest: 2; Layout: @CheckTransmitPathFlushAnswer),
    (Use: AuditAnswer; GroupName: 'GroupDataPath'; CommandName: 'CommandScdQueueConfig'; Group: GroupDataPath;
      Command: CommandScdQueueConfig; IwlGroup: IwlValue_DATA_PATH_GROUP; IwlCommand: IwlValue_SCD_QUEUE_CONFIG_CMD;
      Name: 'SCD_QUEUE_CONFIG_CMD (answer)'; Default: 0; Lowest: 0; Highest: Any; Layout: @CheckQueueAnswer));

  SourceFolder = 'kernel/drivers/network/wireless';
  { The wrappers that pass a group and command through: their callers are
    read instead (Operation's Send, SendWithoutData and
    SendCommandBuffer, the access point's Send, LegacyStation's
    SendWithStatus, PlatformPower's SendTable). }
  GenericSites = 6;

function FindEntry(const GroupName, CommandName: string; Read: Boolean): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(AuditTable) do
    if (AuditTable[Index].CommandName = CommandName) and (AuditTable[Index].GroupName = GroupName) and
      ((AuditTable[Index].Use = AuditRead) = Read) then
      Exit(Index);
  Result := -1;
end;

{ --- Ids and layouts ------------------------------------------------------- }

procedure TestIdsAndLayouts;
var
  Index: Integer;
  Entry: TAuditEntry;
begin
  for Index := 0 to High(AuditTable) do
  begin
    Entry := AuditTable[Index];
    Check((Entry.Group = Entry.IwlGroup) and (Entry.Command = Entry.IwlCommand), Format('%s is %d.%.2x in iwlwifi ' +
      '(the driver: %d.%.2x)', [Entry.Name, Entry.IwlGroup, Entry.IwlCommand, Entry.Group, Entry.Command]));
    Check(Assigned(Entry.Layout), Entry.Name + ': a layout check');
    Entry.Layout();
  end;
end;

{ --- The versions firmware 89 lists ---------------------------------------- }

procedure TestFirmwareVersions(const Folder: string);
var
  Path: string;
  Stream: TFileStream;
  Data: array of Byte;
  Image: ^TFirmwareImage;
  Index, Version: Integer;
  Entry: TAuditEntry;
begin
  Path := IncludeTrailingPathDelimiter(Folder) + 'intel/iwlwifi/iwlwifi-ty-a0-gf-a0-89.ucode';
  if not FileExists(Path) then
  begin
    WriteLn('note: ', Path, ' is not there; the command version checks are skipped');
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  New(Image);
  FillChar(Image^, SizeOf(Image^), 0);
  ParseFirmwareFile(@Data[0], Length(Data), Image^);
  Check(Image^.Valid and (Image^.CommandVersionCount > 100), 'ty-a0-gf-a0-89: its command version table');
  Check(HasCapability(Image^, CapabilityMldApi), 'ty-a0-gf-a0-89: the MLD API (the legacy station path is not used)');
  Check(not HasCapability(Image^, CapabilityDqaSupport),
    'ty-a0-gf-a0-89: no CAPA_DQA_SUPPORT, so no DQA_ENABLE_CMD (as iwl_mvm_up)');
  Check(HasCapability(Image^, CapabilityUmacScan), 'ty-a0-gf-a0-89: the UMAC scan (SCAN_CFG_CMD, SCAN_REQ_UMAC)');
  for Index := 0 to High(AuditTable) do
  begin
    Entry := AuditTable[Index];
    if Entry.Use = AuditSent then
      Version := CommandVersion(Image^, Entry.Group, Entry.Command, Entry.Default)
    else
      Version := NotificationVersion(Image^, Entry.Group, Entry.Command, Entry.Default);
    if Entry.Use = AuditTransmitted then
      Version := CommandVersion(Image^, Entry.Group, Entry.Command, Entry.Default);
    Check((Version >= Entry.Lowest) and (Version <= Entry.Highest), Format('ty-a0-gf-a0-89: %s version %d is one ' +
      'the driver handles (%d-%d)', [Entry.Name, Version, Entry.Lowest, Entry.Highest]));
  end;
  Check(RlcConfigWanted(CommandVersion(Image^, GroupDataPath, CommandRlcConfig, 0)),
    'ty-a0-gf-a0-89: RLC_CONFIG version 2, sent after the PHY context');
  Check(CommandVersion(Image^, GroupLong, CommandPhyContext, 1) = 4, 'ty-a0-gf-a0-89: PHY_CONTEXT version 4');
  Check(CommandVersion(Image^, GroupMacConfiguration, CommandRemainOnChannel, 0) = 3,
    'ty-a0-gf-a0-89: ROC_CMD version 3 (the v5 struct)');
  Check(CommandVersion(Image^, GroupLong, CommandBeaconTemplate, 10) = 13,
    'ty-a0-gf-a0-89: BEACON_TEMPLATE_CMD version 13');
  Dispose(Image);
end;

{ --- The driver's sources ---------------------------------------------------- }

function ReadSource(const Path: string): string;
var
  Lines: TStringList;
  Text: string;
  Index: Integer;
  Depth: Integer;
begin
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    Text := Lines.Text;
  finally
    Lines.Free;
  end;
  (* Comments out ({ } and //), whitespace runs to one space. *)
  Result := '';
  Depth := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if Text[Index] = '{' then
      Inc(Depth)
    else if (Text[Index] = '}') and (Depth > 0) then
      Dec(Depth)
    else if (Depth = 0) and (Text[Index] = '/') and (Index < Length(Text)) and (Text[Index + 1] = '/') then
    begin
      while (Index <= Length(Text)) and (Text[Index] <> #10) do
        Inc(Index);
      Continue;
    end
    else if Depth = 0 then
    begin
      if Text[Index] in [#9, #10, #13, ' '] then
      begin
        if (Result <> '') and (Result[Length(Result)] <> ' ') then
          Result := Result + ' ';
      end
      else
        Result := Result + Text[Index];
    end;
    Inc(Index);
  end;
end;

function IsNameCharacter(Character: Char): Boolean;
begin
  Result := Character in ['A'..'Z', 'a'..'z', '0'..'9', '_', '.'];
end;

{ The first Count arguments of the call whose '(' is at Start. }
procedure CallArguments(const Text: string; Start, Count: Integer; out Arguments: TStringArray);
var
  Index, Depth, Taken: Integer;
  Current: string;
begin
  SetLength(Arguments, Count);
  Taken := 0;
  Depth := 0;
  Current := '';
  Index := Start + 1;
  while (Index <= Length(Text)) and (Taken < Count) do
  begin
    case Text[Index] of
      '(', '[':
        Inc(Depth);
      ')', ']':
        if Depth = 0 then
        begin
          Arguments[Taken] := Trim(Current);
          Inc(Taken);
          Break;
        end
        else
          Dec(Depth);
      ',':
        if Depth = 0 then
        begin
          Arguments[Taken] := Trim(Current);
          Inc(Taken);
          Current := '';
          Inc(Index);
          Continue;
        end;
    end;
    Current := Current + Text[Index];
    Inc(Index);
  end;
  SetLength(Arguments, Taken);
end;

procedure TestSources;
const
  Calls: array[0..6] of string = ('Send', 'SendCommand', 'SendCommandBuffer', 'SendWithStatus', 'SendTable',
    'SendWithoutData', 'ArmWait');
var
  Search: TSearchRec;
  Text, FileName, Before, GroupName, CommandName: string;
  Arguments: TStringArray;
  Used: array[0..High(AuditTable)] of Boolean;
  Call, Position, Found, Index, Generic, Sites, Dispatcher, DispatcherEnd: Integer;
  Read: Boolean;
begin
  FillChar(Used, SizeOf(Used), 0);
  Generic := 0;
  Sites := 0;
  if FindFirst(SourceFolder + '/IntelWireless.*.pas', faAnyFile, Search) <> 0 then
  begin
    Check(False, 'the Intel driver''s sources at ' + SourceFolder);
    Exit;
  end;
  repeat
    FileName := Search.Name;
    Text := ReadSource(SourceFolder + '/' + FileName);
    for Call := 0 to High(Calls) do
    begin
      Position := Pos(Calls[Call] + '(', Text);
      while Position > 0 do
      begin
        Before := Trim(Copy(Text, Position - 12, 12));
        if ((Position = 1) or not IsNameCharacter(Text[Position - 1])) and
          (Copy(Before, Length(Before) - 7, 8) <> 'function') and (Copy(Before, Length(Before) - 8, 9) <> 'procedure') then
        begin
          CallArguments(Text, Position + Length(Calls[Call]), 3, Arguments);
          GroupName := '';
          CommandName := '';
          if (Calls[Call] = 'SendWithStatus') and (Length(Arguments) >= 2) then
          begin
            GroupName := 'GroupLong';
            CommandName := Arguments[1];
          end
          else if Length(Arguments) >= 3 then
          begin
            GroupName := Arguments[1];
            CommandName := Arguments[2];
          end;
          Read := Calls[Call] = 'ArmWait';
          if CommandName = 'Command' then
            Inc(Generic)
          else
          begin
            Inc(Sites);
            Found := FindEntry(GroupName, CommandName, Read);
            Check(Found >= 0, Format('%s: %s(%s, %s) has a row in the command audit', [FileName, Calls[Call],
              GroupName, CommandName]));
            if Found >= 0 then
              Used[Found] := True;
          end;
        end;
        Position := Pos(Calls[Call] + '(', Text, Position + 1);
      end;
    end;
    { The notification dispatcher: every command it names. }
    if FileName = 'IntelWireless.Receive.pas' then
    begin
      Dispatcher := Pos('procedure HandleFirmwarePacket(Context: Pointer', Text);
      Dispatcher := Pos('procedure HandleFirmwarePacket(Context: Pointer', Text, Dispatcher + 1);
      DispatcherEnd := Pos('procedure HandleHardwareCauses', Text, Dispatcher);
      Check((Dispatcher > 0) and (DispatcherEnd > Dispatcher), 'the notification dispatcher in ' + FileName);
      Position := Dispatcher;
      while (Position > 0) and (Position < DispatcherEnd) do
      begin
        Position := Pos('Command', Text, Position + 1);
        if (Position = 0) or (Position >= DispatcherEnd) then
          Break;
        if IsNameCharacter(Text[Position - 1]) then
          Continue;
        Index := Position;
        while (Index <= Length(Text)) and IsNameCharacter(Text[Index]) do
          Inc(Index);
        CommandName := Copy(Text, Position, Index - Position);
        if (CommandName = 'Command') or (Text[Index] <> ':') and (Text[Index] <> ')') then
          Continue;
        Inc(Sites);
        Found := -1;
        for Index := 0 to High(AuditTable) do
          if (AuditTable[Index].Use = AuditRead) and (AuditTable[Index].CommandName = CommandName) then
          begin
            Found := Index;
            Used[Index] := True;
          end;
        Check(Found >= 0, Format('%s: the dispatcher''s %s has a row in the command audit', [FileName, CommandName]));
      end;
    end;
  until FindNext(Search) <> 0;
  FindClose(Search);
  Check(Generic = GenericSites, Format('the driver passes a group and command through %d wrappers (%d expected: ' +
    'a new one needs its callers read here)', [Generic, GenericSites]));
  Check(Sites > 60, Format('the sources name %d command sites', [Sites]));
  for Index := 0 to High(AuditTable) do
    if AuditTable[Index].Use in [AuditSent, AuditRead] then
      Check(Used[Index], Format('%s (%s, %s) is sent or read somewhere in the driver', [AuditTable[Index].Name,
        AuditTable[Index].GroupName, AuditTable[Index].CommandName]));
end;

procedure TestIntelCommandAudit(const FirmwareFolder: string);
begin
  TestIdsAndLayouts;
  TestFirmwareVersions(FirmwareFolder);
  TestSources;
end;

end.
