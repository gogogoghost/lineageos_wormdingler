// SPDX-License-Identifier: GPL-2.0+
#include <asm/cache.h>
#include <asm/global_data.h>
#include <blk.h>
#include <command.h>
#include <linux/string.h>
#include <malloc.h>
#include <membuff.h>
#include <part.h>
#include <stdio.h>
#include <time.h>

DECLARE_GLOBAL_DATA_PTR;

#define TRACE_BYTES (64 * 1024)
#define MISC_BYTES (16 * 1024 * 1024)
#define SECTOR_BYTES 512

static int do_wormdingler_trace(struct cmd_tbl *cmdtp, int flag, int argc,
			       char *const argv[])
{
	struct blk_desc *emmc;
	struct disk_partition misc;
	struct membuff recorded;
	lbaint_t sectors = TRACE_BYTES / SECTOR_BYTES;
	lbaint_t written;
	char *trace;
	int header;

	if (argc != 2)
		return CMD_RET_USAGE;

	printf("[boot] eMMC checkpoint %s at %lu ms\n", argv[1], get_timer(0));
	emmc = blk_get_devnum_by_uclass_id(UCLASS_MMC, 1);
	if (!emmc || emmc->hwpart || emmc->blksz != SECTOR_BYTES ||
	    part_get_info_by_name(emmc, "misc", &misc) != 3 ||
	    misc.size != MISC_BYTES / SECTOR_BYTES) {
		puts("[boot] eMMC trace area unavailable\n");
		return CMD_RET_FAILURE;
	}

	trace = memalign(ARCH_DMA_MINALIGN, TRACE_BYTES);
	if (!trace)
		return CMD_RET_FAILURE;
	memset(trace, 0, TRACE_BYTES);
	header = snprintf(trace, TRACE_BYTES, "WORMDINGLER U-BOOT TRACE v1\n"
			  "checkpoint=%.64s time_ms=%lu console_overflow=%u\n\n",
			  argv[1], get_timer(0), !!(gd->flags & GD_FLG_RECORD_OVF));
	if (header < 0 || header >= TRACE_BYTES - 1)
		header = TRACE_BYTES - 1;
	recorded = gd->console_out;
	membuff_get(&recorded, trace + header, TRACE_BYTES - header - 1);
	written = blk_dwrite(emmc, misc.start + misc.size - sectors, sectors, trace);
	free(trace);
	if (written != sectors) {
		puts("[boot] eMMC trace write failed\n");
		return CMD_RET_FAILURE;
	}
	return CMD_RET_SUCCESS;
}

U_BOOT_CMD(wormdingler_trace, 2, 0, do_wormdingler_trace,
	   "save the recorded console in the eMMC misc diagnostic area", "checkpoint");
