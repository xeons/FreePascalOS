#!/usr/bin/env python3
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

"""
Writes tools/WirelessTest/WirelessTest.IntelLayouts.inc: the sizes of
iwlwifi's firmware command structures and the offsets of their fields,
as the C compiler lays them out from Linux's own headers
(drivers/net/wireless/intel/iwlwifi/fw/api/*.h). The host test
(WirelessTest.IntelCommands) checks the driver's encoders against them,
so a field put at the wrong place or a command of the wrong length is
caught without the hardware.

    make-iwlwifi-layouts.py [IWLWIFI_DIRECTORY]

IWLWIFI_DIRECTORY defaults to the Linux source in ~/Downloads/sources
(iwlwifi-linux/linux-7.3.7/drivers/net/wireless/intel/iwlwifi). The
headers are only read and compiled here, with the stand-ins of
iwlwifi-stubs/ for the kernel's types; the output holds numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT = os.path.expanduser(
    '~/Downloads/sources/iwlwifi-linux/linux-7.3.7/drivers/net/wireless/intel/iwlwifi')

HEADERS = ['commands.h', 'alive.h', 'mac.h', 'mac-cfg.h', 'phy-ctxt.h', 'binding.h', 'time-event.h',
           'sta.h', 'scan.h', 'tx.h', 'txq.h', 'datapath.h', 'rx.h', 'power.h', 'phy.h', 'nvm-reg.h',
           'd3.h', 'offload.h', 'config.h', 'coex.h', 'rs.h', 'system.h', 'context.h', 'debug.h', 'filter.h',
           'stats.h', 'led.h']

# struct: the fields whose offsets the test wants (dotted paths and
# array elements as C writes them).
LAYOUTS = '''
iwl_mac_config_cmd_v3: id_and_color action mac_type local_mld_addr filter_flags wifi_gen_v2.he_support wifi_gen_v2.he_ap_support wifi_gen_v2.eht_support nic_not_ack_enabled client.is_assoc client.esr_transition_timeout client.medium_sync_delay client.assoc_id client.data_policy client.ctwin
iwl_link_config_cmd: action link_id mac_id phy_id local_link_addr modify_mask active listen_lmac cck_rates ofdm_rates cck_short_preamble short_slot protection_flags qos_flags ac htc_trig_based_pkt_ext rand_alloc_ecwmin rand_alloc_ecwmax bi dtim_interval puncture_mask frame_time_rts_th flags flags_mask spec_link_id ul_mu_data_disable ibss_bssid_addr ndp_fdbk_buff_th_exp trig_based_txf bss_color
iwl_ac_qos: cw_min cw_max aifsn fifos_mask edca_txop
iwl_sta_cfg_cmd_v1: sta_id link_id peer_mld_address peer_link_address station_type assoc_id beamform_flags mfp mimo mimo_protection ack_enabled trig_rnd_alloc tx_ampdu_spacing tx_ampdu_max_size sp_length uapsd_acs pkt_ext htc_flags
iwl_remove_sta_cmd: sta_id
iwl_session_prot_cmd: id_and_color action conf_id duration_tu repetition_count interval
iwl_scd_queue_cfg_cmd: operation u.add.sta_mask u.add.tid u.add.flags u.add.cb_size u.add.bc_dram_addr u.add.tfdq_dram_addr u.remove.sta_mask u.remove.tid
iwl_sec_key_cmd: action u.add.sta_mask u.add.key_id u.add.key_flags u.add.key u.add.tkip_mic_rx_key u.add.tkip_mic_tx_key u.add.rx_seq u.add.tx_seq u.remove.sta_mask u.remove.key_id u.remove.key_flags
iwl_tlc_config_cmd_v4: sta_id max_ch_width mode chains sgi_ch_width_supp flags non_ht_rates ht_rates max_mpdu_len max_tx_op
iwl_phy_context_cmd: id_and_color action lmac_id ci sbb_bandwidth sbb_ctrl_channel_loc dsp_cfg_flags reserved
iwl_rlc_config_cmd: phy_id rlc.rx_chain_info sad flags
iwl_tlc_config_cmd_v3: sta_id max_ch_width mode chains flags non_ht_rates ht_rates max_mpdu_len max_tx_op
iwl_umac_scan_abort: uid flags
iwl_umac_scan_start: uid
iwl_dqa_enable_cmd: cmd_queue
iwl_nvm_access_complete_cmd: reserved
iwl_nvm_get_info: reserved
iwl_nvm_get_info_rsp_v4: general.flags general.nvm_version mac_sku.mac_sku_flags phy_sku.tx_chains phy_sku.rx_chains regulatory.lar_enabled regulatory.n_channels regulatory.channel_profile
iwl_mcc_update_resp_v4: status mcc cap time geo_info source_id n_channels channels
iwl_tx_resp: frame_count initial_rate tx_queue status
iwl_missed_beacons_notif_v4: link_id consec_missed_beacons_since_last_rx consec_missed_beacons
iwl_missed_beacons_notif: link_id consec_missed_beacons_since_last_rx consec_missed_beacons
iwl_error_resp: error_type cmd_id bad_cmd_seq_num
iwl_rx_baid_cfg_cmd: remove.sta_id_mask remove.tid remove_v1.baid
union iwl_ppag_table_cmd: #v5 v5.flags v5.gain
iwl_phy_context_cmd_v1: id_and_color action apply_time tx_param_color ci tail
iwl_fw_channel_info: channel band width ctrl_pos
iwl_mac_power_cmd: id_and_color flags keep_alive_seconds rx_data_timeout tx_data_timeout lprx_rssi_threshold skip_dtim_periods qndp_tid uapsd_ac_flags
iwl_mac_power_cmd_v2: id_and_color flags keep_alive_seconds rx_data_timeout tx_data_timeout rx_data_timeout_uapsd tx_data_timeout_uapsd lprx_rssi_threshold skip_dtim_periods snooze_interval qndp_tid uapsd_ac_flags uapsd_max_sp limited_ps_threshold
iwl_device_power_cmd: flags reserved
iwl_beacon_filter_cmd: bf_energy_delta bf_roaming_energy_delta bf_roaming_state bf_temp_threshold bf_temp_fast_filter bf_temp_slow_filter bf_enable_beacon_filter bf_debug_flag bf_escape_timer ba_escape_timer ba_enable_beacon_abort bf_threshold_absolute_low bf_threshold_absolute_high
iwl_mcc_update_cmd: mcc source_id reserved key reserved2
iwl_mcc_update_resp_v8: status mcc cap time geo_info source_id reserved n_channels channels
iwl_mcc_chub_notif: mcc source_id reserved1
iwl_scan_config: enable_cam_mode enable_promiscouos_mode bcast_sta_id reserved tx_chains rx_chains
iwl_soc_configuration_cmd: flags latency
iwl_tx_ant_cfg_cmd: valid
iwl_bt_coex_cmd: mode enabled_modules
iwl_init_extended_cfg_cmd: init_flags
iwl_tx_cmd: len flags offload_assist dram_info rate_n_flags hdr
iwl_rx_mpdu_desc: mpdu_len mac_flags1 mac_flags2 amsdu_info phy_info mac_phy_band raw_csum status reorder_data v3.rss_hash v3.filter_match v3.rate_n_flags v3.energy_a v3.energy_b v3.channel v3.gp2_on_air_rise v3.tsf_on_air_rise
iwl_frame_release: baid reserved nssn
iwl_bar_frame_release: sta_tid ba_info
iwl_rx_baid_cfg_cmd: action alloc.sta_id_mask alloc.tid alloc.ssn alloc.win_size modify.old_sta_id_mask modify.new_sta_id_mask modify.tid remove_v1.baid remove.sta_id_mask remove.tid
iwl_rx_baid_cfg_resp: baid
iwl_compressed_ba_notif: flags sta_id reduced_txp tlc_rate_info retry_cnt query_byte_cnt query_frame_cnt txed done wireless_time tx_rate tfd_cnt ra_tid_cnt
iwl_scan_req_umac_v17: uid ooc_priority scan_params
iwl_scan_req_params_v17: general_params channel_params periodic_params probe_params
iwl_scan_general_params_v11: flags reserved scan_start_mac_or_link_id active_dwell passive_dwell num_of_fragments adwell_default_2g adwell_default_5g adwell_default_social_chn flags2 adwell_max_budget max_out_of_time suspend_time scan_priority passive_dwell[0] num_of_fragments[0] adwell_max_budget
iwl_scan_channel_params_v7: flags count n_aps_override channel_config
iwl_scan_channel_cfg_umac: flags channel_num v2.band v2.iter_count v2.iter_interval v5.psd_20 v5.iter_count v5.iter_interval
iwl_scan_periodic_parms_v1: schedule delay reserved
iwl_scan_probe_params_v4: preq short_ssid_num bssid_num reserved direct_scan short_ssid bssid_array
iwl_scan_probe_req: mac_header band_data common_data buf
iwl_scan_probe_segment: offset len
iwl_umac_scan_complete: uid last_schedule last_iter status ebs_status time_from_last_iter

iwl_umac_scan_iter_complete_notif: uid scanned_channels status bt_status last_channel start_tsf results
iwl_scan_probe_params_v3: preq ssid_num short_ssid_num bssid_num reserved direct_scan short_ssid bssid_array
iwl_scan_channel_params_v4: flags count num_of_aps_override reserved channel_config adwell_ch_override_bitmap
iwl_scan_probe_params_v4: preq
iwl_mac_ctx_cmd: id_and_color action mac_type tsf_id node_addr reserved_for_node_addr bssid_addr reserved_for_bssid_addr cck_rates ofdm_rates protection_flags cck_short_preamble short_slot filter_flags qos_flags ac sta ap go p2p_dev
iwl_mac_data_sta: is_assoc dtim_time dtim_tsf bi reserved1 dtim_interval data_policy listen_interval assoc_id assoc_beacon_arrive_time
iwl_binding_cmd: id_and_color action macs phy lmac_id
iwl_mvm_add_sta_cmd: add_modify awake_acs tid_disable_tx mac_id_n_color addr reserved2 sta_id modify_mask reserved3 station_flags station_flags_msk add_immediate_ba_tid remove_immediate_ba_tid add_immediate_ba_ssn sleep_tx_count sleep_state_flags station_type assoc_id beamform_flags tfd_queue_msk rx_ba_window sp_length uapsd_acs
iwl_mvm_add_sta_key_cmd: common.sta_id common.key_offset common.key_flags common.key common.rx_secur_seq_cnt transmit_seq_cnt
iwl_mvm_add_sta_key_cmd_v1: common
iwl_mvm_add_sta_key_common: sta_id key_offset key_flags key rx_secur_seq_cnt
iwl_mvm_rm_sta_cmd: sta_id reserved
iwl_session_prot_cmd: id_and_color action conf_id duration_tu repetition_count interval
iwl_tx_queue_cfg_cmd: sta_id tid flags cb_size byte_cnt_addr tfdq_addr
iwl_tx_queue_cfg_rsp: queue_number flags write_pointer reserved
iwl_dev_tx_power_cmd_v3_v8: #common #per_band #v8 common per_band v3.per_chain v5.timer_period v8.per_chain v8.enable_ack_reduction v8.per_chain_restriction_changed v8.timer_period v8.flags v8.tpc_vlp_backoff_level
iwl_dev_tx_power_common: set_mode link_id pwr_restriction
iwl_dev_tx_power_cmd_v5: per_chain enable_ack_reduction per_chain_restriction_changed timer_period
iwl_dev_tx_power_cmd_v8: per_chain enable_ack_reduction per_chain_restriction_changed timer_period flags tpc_vlp_backoff_level
iwl_geo_tx_power_profiles_cmd_v5: ops table table_revision
iwl_geo_tx_power_profiles_cmd_v4: ops table table_revision
iwl_geo_tx_power_profiles_cmd_v3: ops table table_revision
iwl_geo_tx_power_profiles_cmd_v2: ops table table_revision
iwl_geo_tx_power_profiles_cmd_v1: ops table
iwl_lari_config_change_cmd_v1: config_bitmap
iwl_lari_config_change_cmd_v6: config_bitmap force_disable_channels_bitmap
iwl_lari_config_change_cmd_v8: config_bitmap edt_bitmap
iwl_tas_config_cmd_v2_v4: #common #v4 common.block_list_size common.block_list_array v4.override_tas_iec v4.enable_tas_iec v4.usa_tas_uhb_allowed v4.uhb_allowed_flags v3.override_tas_iec v3.enable_tas_iec
iwl_tas_config_cmd_common: block_list_size block_list_array
iwl_dev_tx_power_cmd_v4: per_chain enable_ack_reduction
iwl_dev_tx_power_cmd_v3: per_chain
iwl_per_chain_offset: max_tx_power chain_a chain_b
iwl_tas_config_cmd: block_list_size block_list_array reserved tas_config_info
iwl_lari_config_change_cmd: oem_11bn_allow_bitmap config_bitmap oem_uhb_allow_bitmap oem_11ax_allow_bitmap oem_unii4_allow_bitmap chan_state_active_bitmap force_disable_channels_bitmap edt_bitmap oem_320mhz_allow_bitmap oem_11be_allow_bitmap oem_11bn_allow_bitmap
iwl_sar_offset_mapping_cmd: offset_map reserved
iwl_wowlan_config_cmd_v6: wakeup_filter wowlan_ba_teardown_tids is_11n_connection offloading_tid flags sta_id reserved
iwl_wowlan_kek_kck_material_cmd_v4: kck kek kck_len kek_len replay_ctr akm gtk_cipher igtk_cipher bigtk_cipher
iwl_wowlan_rsc_tsc_params_cmd: ucast_rsc mcast_rsc sta_id mcast_key_id_map

iwl_d3_manager_config: min_sleep_time wakeup_flags wakeup_host_timer
iwl_wowlan_info_notif_v3: gtk igtk bigtk replay_ctr pattern_number reserved1 qos_seq_ctr wakeup_reasons num_of_gtk_rekeys transmitted_ndps received_beacons tid_tear_down station_id reserved2
iwl_wowlan_wake_pkt_notif: wake_packet_length station_id reserved wake_packet
iwl_d3_end_notif: flags
iwl_alive_ntf_v7: status flags lmac_data umac_data sku_id
iwl_rfh_queue_config: num_queues reserved data
iwl_rfh_queue_data: q_num enable reserved urbd_stts_wrptr fr_bd_cb ur_bd_cb
iwl_rss_config_cmd: flags hash_mask reserved secret_key indirection_table
iwl_rxq_sync_cmd: flags rxq_mask count payload
iwl_mac_beacon_cmd: byte_cnt flags short_ssid reserved link_id tim_idx tim_size btwt_offset ecsa_offset csa_offset frame
iwl_roc_req: action activity sta_id channel_info node_addr max_delay duration interval repetitions
iwl_roc_req_v5: action activity sta_id channel_info node_addr max_delay duration
iwl_roc_notif: success started activity
iwl_aux_sta_cmd: sta_id lmac_id mac_addr
iwl_mac_config_cmd_v3: p2p_dev.is_disc_extended
iwl_alive_ntf: status flags lmac_data[0].dbg_ptrs.error_event_table_ptr lmac_data[1] umac_data.dbg_ptrs.error_info_addr sku_id imr platform_id
iwl_context_info_v2: version size config prph_info_base_addr cr_head_idx_arr_base_addr tr_tail_idx_arr_base_addr cr_tail_idx_arr_base_addr tr_head_idx_arr_base_addr cr_idx_arr_size tr_idx_arr_size mtr_base_addr mcr_base_addr mtr_size mcr_size prph_scratch_base_addr prph_scratch_size
iwl_prph_scratch: ctrl_cfg.version.mac_id ctrl_cfg.version.version ctrl_cfg.version.size ctrl_cfg.control.control_flags ctrl_cfg.control.control_flags_ext ctrl_cfg.pnvm_cfg.pnvm_base_addr ctrl_cfg.pnvm_cfg.pnvm_size ctrl_cfg.rbd_cfg.free_rbd_addr ctrl_cfg.step_cfg dram.common.umac_img dram.common.lmac_img dram.common.virtual_img dram.fseq_img
iwl_prph_info: boot_stage_mirror ipc_status_mirror sleep_notif
iwl_shared_mem_cfg: rxfifo2_size lmac_num lmac_smem rxfifo2_control_size
iwl_shared_mem_lmac_cfg: txfifo_addr txfifo_size rxfifo1_addr rxfifo1_size
temp_report_ths_cmd: num_temps thresholds
iwl_led_cmd: status
iwl_txpower_constraints_cmd: link_id ap_type eirp_pwr psd_pwr reserved
iwl_system_statistics_cmd: cfg_mask config_time_sec type_id_mask
iwl_system_statistics_end_notif: time_stamp
iwl_mcast_filter_cmd: filter_own port_id count pass_all bssid reserved addr_list
iwl_compressed_ba_notif: tfd
iwl_compressed_ba_tfd: q_num tfd_index scd_queue tid reserved
iwl_session_prot_notif: mac_link_id status start conf_id
iwl_tlc_update_notif: sta_id flags rate amsdu_size amsdu_enabled
ct_kill_notif: temperature dts scheme
iwl_dts_measurement_notif: temp voltage threshold_idx
iwl_tx_path_flush_cmd: sta_id tid_mask reserved
iwl_tx_path_flush_cmd_rsp: sta_id num_flushed_queues queues
iwl_flush_queue_info: tid queue_num read_before_flush read_after_flush
iwl_tx_resp: frame_count initial_rate tx_queue status ra_tid
iwl_rx_completion_desc: rbid flags
iwl_rx_transfer_desc: rbid addr
'''

# Firmware numbers the driver writes or reads (band numbers, command
# ids, flags), emitted as IwlValue_<name>.
VALUES = '''
PHY_BAND_5 PHY_BAND_24 PHY_BAND_6
SCAN_CFG_CMD SCAN_REQ_UMAC SCAN_ABORT_UMAC SCAN_COMPLETE_UMAC SCAN_START_NOTIFICATION_UMAC SCAN_ITERATION_COMPLETE_UMAC
REPLY_RX_MPDU_CMD IWL_SCAN_OFFLOAD_COMPLETED IWL_SCAN_OFFLOAD_ABORTED
IWL_UMAC_SCAN_GEN_FLAGS_V2_PASS_ALL IWL_UMAC_SCAN_GEN_FLAGS_V2_FORCE_PASSIVE IWL_CHAN_CFG_FLAGS_BAND_POS
IWL_RX_MPDU_MAC_PHY_BAND_BAND_MASK IWL_RX_MPDU_MFLG2_PAD
IWL_RX_MPDU_STATUS_CRC_OK IWL_RX_MPDU_STATUS_OVERRUN_OK
LEGACY_GROUP LONG_GROUP SYSTEM_GROUP MAC_CONF_GROUP PHY_OPS_GROUP DATA_PATH_GROUP PROT_OFFLOAD_GROUP
REGULATORY_AND_NVM_GROUP
UCODE_ALIVE_NTFY INIT_COMPLETE_NOTIF REPLY_ERROR PHY_CONTEXT_CMD TX_CMD POWER_TABLE_CMD TX_ANT_CONFIGURATION_CMD
BT_CONFIG REDUCE_TX_POWER_CMD MAC_PM_POWER_TABLE MCC_UPDATE_CMD MCC_CHUB_UPDATE_CMD BEACON_TEMPLATE_CMD
D3_CONFIG_CMD WOWLAN_CONFIGURATION REPLY_BEACON_FILTERING_CMD MISSED_BEACONS_NOTIFICATION FRAME_RELEASE
BAR_FRAME_RELEASE MAC_CONTEXT_CMD BINDING_CONTEXT_CMD ADD_STA ADD_STA_KEY REMOVE_STA SCD_QUEUE_CFG
SOC_CONFIGURATION_CMD INIT_EXTENDED_CFG_CMD
SESSION_PROTECTION_CMD MAC_CONFIG_CMD LINK_CONFIG_CMD STA_CONFIG_CMD AUX_STA_CMD STA_REMOVE_CMD ROC_CMD ROC_NOTIF
MISSED_BEACONS_NOTIF
PER_CHAIN_LIMIT_OFFSET_CMD PER_PLATFORM_ANT_GAIN_CMD
DQA_ENABLE_CMD RLC_CONFIG_CMD TLC_MNG_CONFIG_CMD RX_BAID_ALLOCATION_CONFIG_CMD SCD_QUEUE_CONFIG_CMD SEC_KEY_CMD
NVM_ACCESS_COMPLETE LARI_CONFIG_CHANGE NVM_GET_INFO TAS_CONFIG PNVM_INIT_COMPLETE_NTFY
WOWLAN_INFO_NOTIFICATION
FW_CTXT_ACTION_ADD FW_CTXT_ACTION_MODIFY FW_CTXT_ACTION_REMOVE FW_CTXT_INVALID
LINK_CONTEXT_MODIFY_ACTIVE LINK_CONTEXT_MODIFY_RATES_INFO LINK_CONTEXT_MODIFY_PROTECT_FLAGS
LINK_CONTEXT_MODIFY_QOS_PARAMS LINK_CONTEXT_MODIFY_BEACON_TIMING LINK_CONTEXT_MODIFY_HE_PARAMS
LINK_CONTEXT_MODIFY_BSS_COLOR_DISABLE LINK_CONTEXT_MODIFY_EHT_PARAMS LINK_CONTEXT_MODIFY_ALL LINK_FLG_BSS_COLOR_DIS
LINK_PROT_FLG_TGG_PROTECT LINK_PROT_FLG_HT_PROT LINK_PROT_FLG_FAT_PROT LINK_FLG_MU_EDCA_CW MAC_QOS_FLG_UPDATE_EDCA
MAC_QOS_FLG_TGN PROTECTED_TWT_SUPPORTED COEX_HIGH_PRIORITY_ENABLE
IWL_TLC_MNG_CFG_FLAGS_STBC_MSK IWL_TLC_MNG_CFG_FLAGS_LDPC_MSK IWL_TLC_MNG_CFG_FLAGS_HE_DCM_NSS_1_MSK
IWL_TLC_MNG_MODE_NON_HT IWL_TLC_MNG_MODE_HT IWL_TLC_MNG_MODE_VHT IWL_TLC_MNG_MODE_HE
IWL_TLC_MNG_CH_WIDTH_20MHZ IWL_TLC_MNG_CH_WIDTH_40MHZ IWL_TLC_MNG_CH_WIDTH_80MHZ IWL_TLC_MNG_CH_WIDTH_160MHZ
IWL_HE_HTC_SUPPORT IWL_HE_HTC_LINK_ADAP_UNSOLICITED IWL_HE_HTC_LINK_ADAP_BOTH IWL_HE_HTC_BSR_SUPP IWL_HE_HTC_OMI_SUPP
IWL_HE_HTC_BQR_SUPP IWL_HE_PKT_EXT_BPSK IWL_HE_PKT_EXT_NONE
POWER_FLAGS_POWER_SAVE_ENA_MSK POWER_FLAGS_POWER_MANAGEMENT_ENA_MSK POWER_FLAGS_SKIP_OVER_DTIM_MSK
BT_COEX_MPLUT_ENABLED BT_COEX_SYNC2SCO_ENABLED BT_COEX_HIGH_BAND_RET
IWL_SEC_KEY_FLAG_CIPHER_WEP IWL_SEC_KEY_FLAG_CIPHER_CCMP IWL_SEC_KEY_FLAG_CIPHER_TKIP IWL_SEC_KEY_FLAG_CIPHER_GCMP
IWL_SEC_KEY_FLAG_KEY_SIZE IWL_SEC_KEY_FLAG_MFP IWL_SEC_KEY_FLAG_MCAST_KEY
ECHO_CMD SHARED_MEM_CFG SHARED_MEM_CFG_CMD REPLY_THERMAL_MNG_BACKOFF TEMP_REPORTING_THRESHOLDS_CMD
AP_TX_POWER_CONSTRAINTS_CMD CT_KILL_NOTIFICATION DTS_MEASUREMENT_NOTIF_WIDE DTS_MEASUREMENT_NOTIFICATION LEDS_CMD
MCAST_FILTER_CMD SYSTEM_STATISTICS_CMD SYSTEM_STATISTICS_END_NOTIF BA_NOTIF SESSION_PROTECTION_NOTIF TLC_MNG_UPDATE_NOTIF
IWL_STATS_CFG_FLG_DISABLE_NTFY_MSK IWL_STATS_CFG_FLG_ON_DEMAND_NTFY_MSK IWL_STATS_CFG_FLG_RESET_MSK
IWL_STATS_NTFY_TYPE_ID_OPER IWL_STATS_NTFY_TYPE_ID_OPER_PART1 IWL_TLC_NOTIF_FLAG_RATE IWL_TLC_NOTIF_FLAG_AMSDU
MAX_MCAST_FILTERING_ADDRESSES DEFAULT_TPE_TX_POWER IWL_6GHZ_AP_TYPE_LPI IWL_6GHZ_AP_TYPE_SP IWL_6GHZ_AP_TYPE_VLP
IWL_SCAN_CHANNEL_FLAG_EBS IWL_SCAN_CHANNEL_FLAG_EBS_ACCURATE IWL_SCAN_CHANNEL_FLAG_CACHE_ADD
IWL_SCAN_CHANNEL_FLAG_ENABLE_CHAN_ORDER IWL_SCAN_CHANNEL_FLAG_6G_PSC_NO_FILTER IWL_SCAN_EBS_SUCCESS IWL_SCAN_EBS_INACTIVE
IWL_UHB_CHAN_CFG_FLAG_UNSOLICITED_PROBE_RES IWL_UHB_CHAN_CFG_FLAG_FORCE_PASSIVE
TXPATH_FLUSH IWL_TX_FLUSH_QUEUE_RSP IWL_SCD_QUEUE_REMOVE SESSION_PROTECT_CONF_ASSOC
IWL_RX_MPDU_STATUS_KEY_VALID IWL_RX_MPDU_STATUS_ICV_OK IWL_RX_MPDU_STATUS_MIC_OK IWL_RX_MPDU_STATUS_REPLAY_ERROR
IWL_RX_MPDU_STATUS_SEC_MASK IWL_RX_MPDU_STATUS_SEC_NONE IWL_RX_MPDU_STATUS_SEC_WEP IWL_RX_MPDU_STATUS_SEC_CCM
IWL_RX_MPDU_STATUS_SEC_TKIP IWL_RX_MPDU_STATUS_SEC_EXT_ENC IWL_RX_MPDU_STATUS_SEC_GCM IWL_RX_MPDU_STATUS_SEC_UNKNOWN
IWL_RX_MPDU_STATUS_DECRYPTED IWL_RX_MPDU_STATUS_DUPLICATE IWL_RX_MPDU_MFLG1_MIC_CRC_LEN_MASK
IWL_RX_MPDU_MFLG2_AMSDU IWL_RX_MPDU_AMSDU_SUBFRAME_IDX_MASK IWL_RX_MPDU_AMSDU_LAST_SUBFRAME IWL_RX_MPDU_PHY_AMPDU
IWL_RX_MPDU_REORDER_NSSN_MASK IWL_RX_MPDU_REORDER_SN_MASK IWL_RX_MPDU_REORDER_SN_SHIFT IWL_RX_MPDU_REORDER_BAID_MASK
IWL_RX_MPDU_REORDER_BAID_SHIFT IWL_RX_MPDU_REORDER_BA_OLD_SN IWL_RX_REORDER_DATA_INVALID_BAID
IWL_BAR_FRAME_RELEASE_TID_MASK IWL_BAR_FRAME_RELEASE_STA_MASK IWL_BAR_FRAME_RELEASE_NSSN_MASK
IWL_BAR_FRAME_RELEASE_BAID_MASK TX_STATUS_MSK TX_STATUS_SUCCESS TX_STATUS_DIRECT_DONE
IWL_TX_FLAGS_CMD_RATE IWL_TX_FLAGS_ENCRYPT_DIS IWL_TX_FLAGS_HIGH_PRI TX_CMD_OFFLD_MH_SIZE TX_CMD_OFFLD_PAD
TX_CMD_OFFLD_AMSDU
RATE_MCS_ANT_POS RATE_MCS_ANT_A_MSK RATE_MCS_ANT_B_MSK RATE_MCS_MOD_TYPE_LEGACY_OFDM RATE_MCS_MOD_TYPE_CCK RATE_MCS_CCK_MSK_V1
IWL_RATE_1M_INDEX IWL_RATE_6M_INDEX IWL_RATE_54M_INDEX IWL_FIRST_OFDM_RATE
IWL_RATE_1M_PLCP IWL_RATE_2M_PLCP IWL_RATE_5M_PLCP IWL_RATE_11M_PLCP IWL_RATE_6M_PLCP IWL_RATE_9M_PLCP
IWL_RATE_12M_PLCP IWL_RATE_18M_PLCP IWL_RATE_24M_PLCP IWL_RATE_36M_PLCP IWL_RATE_48M_PLCP IWL_RATE_54M_PLCP
TX_STATUS_FAIL_SHORT_LIMIT
FH_RSCSR_FRAME_SIZE_MSK FH_RSCSR_FRAME_INVALID FH_RSCSR_FRAME_ALIGN IWL_RX_CD_FLAGS_FRAGMENTED
'''

# Transport definitions that live in headers too entangled with the
# kernel to include whole: the lines are copied out (file, #define names,
# struct names).
EXTRACTS = [
    ('iwl-trans.h', ['FH_RSCSR_FRAME_SIZE_MSK', 'FH_RSCSR_FRAME_INVALID', 'FH_RSCSR_FRAME_ALIGN'], []),
    ('pcie/gen1_2/internal.h', ['IWL_RX_CD_FLAGS_FRAGMENTED'], ['iwl_rx_transfer_desc', 'iwl_rx_completion_desc']),
]


def extracted(iwlwifi):
    lines = []
    for name, defines, structs in EXTRACTS:
        with open(os.path.join(iwlwifi, name)) as source:
            text = source.read()
        for define in defines:
            match = re.search(r'^#define\s+%s\b.*$' % define, text, re.M)
            if not match:
                sys.exit('no %s in %s' % (define, name))
            lines.append(match.group(0))
        for struct in structs:
            match = re.search(r'^struct %s \{.*?^\} __packed;' % struct, text, re.M | re.S)
            if not match:
                sys.exit('no struct %s in %s' % (struct, name))
            lines.append(match.group(0))
    return '\n'.join(lines)


# The PCIe transport's context-info header (pcie/) is not a firmware API
# header: it wants these few kernel names, which its structures do not
# use, declared first.
PCIE_PRELUDE = '''typedef unsigned long long dma_addr_t;
#define IPC_DRAM_MAP_ENTRY_NUM_MAX 64
struct iwl_trans; struct iwl_fw; struct fw_img; struct iwl_pnvm_image; struct iwl_ucode_capabilities;
#include "pcie/iwl-context-info-v2.h"'''


def pascal_name(text):
    return re.sub(r'[^A-Za-z0-9]', '_', text).replace('__', '_').strip('_')


def main():
    iwlwifi = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    if not os.path.isdir(os.path.join(iwlwifi, 'fw', 'api')):
        sys.exit('no iwlwifi source at ' + iwlwifi)
    entries = []
    for line in filter(str.strip, LAYOUTS.strip().splitlines()):
        name, fields = line.split(':', 1)
        entries.append((name.strip(), fields.split()))
    program = ['#include <linux/types.h>', '#include <stdio.h>']
    program += ['#include "fw/api/%s"' % header for header in HEADERS]
    program.append(PCIE_PRELUDE)
    program.append(extracted(iwlwifi))
    program.append('int main(void) {')
    seen = set()
    for name, fields in entries:
        # 'union <name>' for a union; '#member' gives that member's size
        # (IwlSize_<name>_<member>), for a command sent as one member.
        kind, _, name = name.rpartition(' ')
        kind = kind or 'struct'
        key = name
        if key not in seen:
            program.append('printf("  IwlSize_%s = %%zu;\\n", sizeof(%s %s));' % (pascal_name(name), kind, name))
        for field in fields:
            if field.startswith('#'):
                member = field[1:]
                program.append('printf("  IwlSize_%s_%s = %%zu;\\n", sizeof(((%s %s *)0)->%s));' % (
                    pascal_name(name), pascal_name(member), kind, name, member))
                continue
            constant = 'IwlAt_%s_%s' % (pascal_name(name), pascal_name(field))
            if constant in seen:
                continue
            seen.add(constant)
            program.append('printf("  %s = %%zu;\\n", offsetof(%s %s, %s));' % (constant, kind, name, field))
        seen.add(key)
    for value in VALUES.split():
        program.append('printf("  IwlValue_%s = %%lld;\\n", (long long)(%s));' % (value, value))
    program.append('return 0; }')
    with tempfile.TemporaryDirectory() as scratch:
        source = os.path.join(scratch, 'layouts.c')
        binary = os.path.join(scratch, 'layouts')
        with open(source, 'w') as output:
            output.write('\n'.join(program) + '\n')
        subprocess.run(['gcc', '-w', '-I', os.path.join(HERE, 'iwlwifi-stubs'), '-I', iwlwifi, '-I',
                        os.path.join(iwlwifi, 'fw', 'api'), '-o', binary, source], check=True)
        values = subprocess.run([binary], check=True, capture_output=True, text=True).stdout
    target = os.path.join(HERE, 'WirelessTest.IntelLayouts.inc')
    with open(target, 'w') as output:
        output.write('{ Generated by tools/WirelessTest/make-iwlwifi-layouts.py from iwlwifi\'s\n'
                     '  firmware API headers and its context-info header (Linux 7.3): the sizes of the command structures\n'
                     '  and the offsets of their fields as the C compiler lays them out. Do not\n'
                     '  edit; run the script again. }\n')
        output.write('const\n')
        output.write(values)
    print('wrote', target)


if __name__ == '__main__':
    main()
