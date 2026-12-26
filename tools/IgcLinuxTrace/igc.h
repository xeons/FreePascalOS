/* In place of igc.h (struct igc_adapter): what igc_base.c needs. */
#ifndef _IGC_H_
#define _IGC_H_
#include "igc_hw.h"
/* igc.h's, which igc_rx_fifo_flush_base uses. */
#define IGC_RXDCTL_QUEUE_ENABLE	0x02000000
#endif
