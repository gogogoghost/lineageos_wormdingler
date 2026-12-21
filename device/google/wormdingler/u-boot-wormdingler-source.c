// SPDX-License-Identifier: GPL-2.0+
#include <blk.h>
#include <command.h>
#include <env.h>
#include <init.h>
#include <linux/ctype.h>
#include <linux/libfdt.h>
#include <linux/string.h>
#include <part.h>
#include <stdio.h>
#include <u-boot/uuid.h>

#define KERN_GUID_ARG "wormdingler.kern_guid="
#define EMMC_DEVICE 1

static int read_handoff_uuid(void)
{
	const void *fdt = (const void *)get_prev_bl_fdt_addr();
	const char *arg;
	char uuid[UUID_STR_LEN + 1] = { 0 };
	int len;
	int chosen;

	if (!fdt || fdt_check_header(fdt))
		return CMD_RET_FAILURE;
	chosen = fdt_path_offset(fdt, "/chosen");
	arg = fdt_getprop(fdt, chosen, "bootargs", &len);
	if (!arg || len < 1 || arg[len - 1])
		return CMD_RET_FAILURE;

	while (*arg) {
		const char *end = arg;

		while (*end && !isspace(*end))
			end++;
		if (!strncmp(arg, KERN_GUID_ARG, sizeof(KERN_GUID_ARG) - 1)) {
			if (*uuid || end - arg != sizeof(KERN_GUID_ARG) - 1 + UUID_STR_LEN)
				return CMD_RET_FAILURE;
			memcpy(uuid, arg + sizeof(KERN_GUID_ARG) - 1, UUID_STR_LEN);
			if (!uuid_str_valid(uuid))
				return CMD_RET_FAILURE;
		}
		arg = end;
		while (isspace(*arg))
			arg++;
	}

	if (!*uuid || env_set("boot_source_uuid", uuid))
		return CMD_RET_FAILURE;
	printf("[boot] Depthcharge KERN-A UUID %s\n", uuid);
	return CMD_RET_SUCCESS;
}

static int find_boot_source(enum uclass_id media, const char *name)
{
	const char *uuid = env_get("boot_source_uuid");
	int first = media == UCLASS_MMC ? EMMC_DEVICE : 0;
	int last = media == UCLASS_MMC ? EMMC_DEVICE : blk_find_max_devnum(media);
	int match = -1;

	if (!uuid)
		return CMD_RET_FAILURE;
	for (int number = first; number <= last; number++) {
		struct blk_desc *disk = blk_get_devnum_by_uclass_id(media, number);
		struct disk_partition kernel;

		if (!disk || part_get_info(disk, 1, &kernel) ||
		    strcmp((const char *)kernel.name, "KERN-A") || strcasecmp(kernel.uuid, uuid))
			continue;
		if (match >= 0) {
			printf("[boot] duplicate KERN-A UUID on %s disks\n", name);
			return CMD_RET_FAILURE;
		}
		match = number;
	}

	if (match < 0 || env_set_ulong("boot_device", match) ||
	    env_set("boot_part_uuid", uuid))
		return CMD_RET_FAILURE;
	printf("[boot] matched Depthcharge KERN-A on %s %d\n", name, match);
	return CMD_RET_SUCCESS;
}

static int do_wormdingler_source(struct cmd_tbl *cmdtp, int flag, int argc,
				char *const argv[])
{
	if (argc != 2)
		return CMD_RET_USAGE;
	if (!strcmp(argv[1], "handoff")) {
		env_set("boot_source_uuid", NULL);
		return read_handoff_uuid();
	}
	if (!strcmp(argv[1], "mmc"))
		return find_boot_source(UCLASS_MMC, "mmc");
	if (!strcmp(argv[1], "usb"))
		return find_boot_source(UCLASS_USB, "usb");
	return CMD_RET_USAGE;
}

U_BOOT_CMD(wormdingler_source, 2, 0, do_wormdingler_source,
	   "find the disk whose KERN-A was loaded by Depthcharge", "handoff|mmc|usb");
