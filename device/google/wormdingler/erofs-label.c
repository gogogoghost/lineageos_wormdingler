// SPDX-License-Identifier: GPL-2.0-or-later

#include <fcntl.h>
#include <stdio.h>
#include <string.h>

#include "erofs/config.h"
#include "erofs/inode.h"

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "Usage: %s IMAGE PATH\n", argv[0]);
        return 2;
    }

    erofs_init_configure();
    int err = erofs_dev_open(&g_sbi, argv[1], O_RDONLY);
    if (err < 0)
        goto finish;

    err = erofs_read_superblock(&g_sbi);
    if (err < 0)
        goto close_image;

    struct erofs_inode inode = { .sbi = &g_sbi };
    err = erofs_ilookup(argv[2], &inode);
    if (err < 0)
        goto put_super;

    char label[4096];
    err = erofs_getxattr(&inode, "security.selinux", label, sizeof(label) - 1);
    if (err >= 0) {
        label[err] = '\0';
        puts(label);
    }

put_super:
    erofs_put_super(&g_sbi);
close_image:
    erofs_dev_close(&g_sbi);
finish:
    erofs_exit_configure();
    if (err < 0) {
        fprintf(stderr, "%s:%s: %s\n", argv[1], argv[2], strerror(-err));
        return 1;
    }
    return 0;
}
