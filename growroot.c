/*
 * growroot - expand the ext4 root partition (MBR p2) to fill the SD card.
 *
 * Runs early in rcS on a real SD install. It rewrites the MBR size field of
 * partition 2, asks the kernel to resize the partition in place
 * (BLKPG_RESIZE_PARTITION works even while mounted), then execs resize2fs
 * (online ext4 resize) if the filesystem is smaller than the partition.
 * In the ramdisk image root is not a block device, so it exits silently.
 *
 * The partition layout is the one built by make-sd-image.sh:
 *   p1 /boot ext2 (SAIMAA_BOOT), p2 / ext4 (SAIMAA_ROOT), MBR.
 *
 * Build (static ARM hard-float musl, bundled in rootfs/usr/sbin/growroot):
 *   zig cc -target arm-linux-musleabihf -static -Os -s growroot.c \
 *       -o rootfs/usr/sbin/growroot
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <linux/blkpg.h>
#include <linux/fs.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

static uint32_t get_le32(const unsigned char *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint16_t get_le16(const unsigned char *p)
{
	return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}

static void put_le32(unsigned char *p, uint32_t v)
{
	p[0] = (unsigned char)(v & 0xff);
	p[1] = (unsigned char)((v >> 8) & 0xff);
	p[2] = (unsigned char)((v >> 16) & 0xff);
	p[3] = (unsigned char)((v >> 24) & 0xff);
}

/*
 * Find the disk and partition backing "/" through sysfs.
 * Returns 0 on success, 1 when root is not a partitioned mmcblk device
 * (e.g. the ramdisk), -1 on an unexpected error.
 */
static int detect_root_partition(char *disk, size_t disk_len,
				 char *part, size_t part_len, int *partno)
{
	struct stat st;
	char link[PATH_MAX], resolved[PATH_MAX], tmp[PATH_MAX];
	char partname[256], diskname[256], path[PATH_MAX];
	FILE *f;
	unsigned int maj, min;
	char *base, *dir;

	if (stat("/", &st) != 0)
		return -1;
	maj = major(st.st_dev);
	min = minor(st.st_dev);
	snprintf(link, sizeof(link), "/sys/dev/block/%u:%u", maj, min);
	if (!realpath(link, resolved)) {
		/* rootfs/ramfs (initramfs) has no /sys/dev/block entry */
		return 1;
	}

	if (snprintf(tmp, sizeof(tmp), "%s", resolved) >= (int)sizeof(tmp))
		return -1;
	base = basename(tmp);
	if (snprintf(partname, sizeof(partname), "%s", base) >=
	    (int)sizeof(partname))
		return -1;

	if (snprintf(tmp, sizeof(tmp), "%s", resolved) >= (int)sizeof(tmp))
		return -1;
	dir = dirname(tmp);
	base = basename(dir);
	if (snprintf(diskname, sizeof(diskname), "%s", base) >=
	    (int)sizeof(diskname))
		return -1;

	/* Only MMC/SD devices; make-sd-image.sh target is mmcblk*. */
	if (strncmp(diskname, "mmcblk", 6) != 0)
		return 1;

	snprintf(path, sizeof(path), "%s/partition", resolved);
	f = fopen(path, "r");
	if (!f)
		return 1;
	if (fscanf(f, "%d", partno) != 1) {
		fclose(f);
		return 1;
	}
	fclose(f);
	/* Current layout is always p2 (/); never touch another layout. */
	if (*partno != 2)
		return 1;

	if (snprintf(disk, disk_len, "/dev/%s", diskname) >= (int)disk_len)
		return -1;
	if (snprintf(part, part_len, "/dev/%s", partname) >= (int)part_len)
		return -1;
	return 0;
}

static int device_bytes(int fd, uint64_t *bytes)
{
	struct stat st;
	uint64_t v;

	if (fstat(fd, &st) != 0)
		return -1;
	if (S_ISREG(st.st_mode)) {
		*bytes = (uint64_t)st.st_size;
		return 0;
	}
	if (S_ISBLK(st.st_mode)) {
		if (ioctl(fd, BLKGETSIZE64, &v) != 0)
			return -1;
		*bytes = v;
		return 0;
	}
	return -1;
}

/* Returns 0 on success, 1 if the filesystem cannot be inspected. */
static int ext4_geometry(const char *dev, uint64_t *blocks,
			 uint64_t *block_size)
{
	unsigned char sb[1024];
	uint16_t magic;
	uint32_t log_block_size, incompat;
	uint64_t count;
	int fd = open(dev, O_RDONLY);

	if (fd < 0)
		return 1;
	if (pread(fd, sb, sizeof(sb), 1024) != (ssize_t)sizeof(sb)) {
		close(fd);
		return 1;
	}
	close(fd);

	magic = get_le16(sb + 0x38);
	if (magic != 0xef53)
		return 1;
	log_block_size = get_le32(sb + 0x18);
	if (log_block_size > 6)
		return 1;
	*block_size = 1024ULL << log_block_size;
	count = get_le32(sb + 0x04);
	incompat = get_le32(sb + 0x60);
	if (incompat & 0x80)	/* EXT4_FEATURE_INCOMPAT_64BIT */
		count |= (uint64_t)get_le32(sb + 0x150) << 32;
	*blocks = count;
	return 0;
}

/*
 * Grow partition `pno` of an MBR disk to the end of the medium.
 * mbr_only is used by the offline test helper.
 * Returns 0 on success, 1 on transient error (next boot finishes), 2 on error.
 */
static int grow_disk(const char *disk, int pno, const char *part,
		     int mbr_only)
{
	unsigned char mbr[512];
	unsigned char *e;
	int fd, i, is_blk = 0;
	uint64_t disk_bytes = 0, total_sectors, new_sectors;
	uint32_t old_start, old_size;

	fd = open(disk, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "growroot: open %s: %s\n", disk,
			strerror(errno));
		return 2;
	}
	if (device_bytes(fd, &disk_bytes) != 0 || disk_bytes < 512) {
		fprintf(stderr, "growroot: cannot get size of %s\n", disk);
		close(fd);
		return 2;
	}
	if (pread(fd, mbr, sizeof(mbr), 0) != (ssize_t)sizeof(mbr)) {
		fprintf(stderr, "growroot: cannot read MBR from %s\n", disk);
		close(fd);
		return 2;
	}
	if (mbr[510] != 0x55 || mbr[511] != 0xaa) {
		/* Not an MBR (e.g. GPT): do not touch it. */
		close(fd);
		return 0;
	}
	/* Refuse to grow over p3/p4 if a different layout added entries. */
	for (i = 2; i < 4; i++) {
		unsigned char *other = mbr + 446 + 16 * i;
		if (other[4] != 0 || get_le32(other + 12) != 0) {
			fprintf(stderr,
				"growroot: %s has another partition entry, not growing\n",
				disk);
			close(fd);
			return 0;
		}
	}
	e = mbr + 446 + 16 * (pno - 1);
	if (e[4] != 0x83) {
		/* Not our Linux p2; leave foreign layouts alone. */
		close(fd);
		return 0;
	}
	old_start = get_le32(e + 8);
	old_size = get_le32(e + 12);
	if (old_start == 0 || old_size == 0) {
		fprintf(stderr, "growroot: invalid p%d entry in %s\n", pno,
			disk);
		close(fd);
		return 2;
	}
	total_sectors = disk_bytes / 512;
	if (total_sectors <= old_start) {
		fprintf(stderr, "growroot: p%d start beyond end of %s\n", pno,
			disk);
		close(fd);
		return 2;
	}
	new_sectors = total_sectors - old_start;
	if (new_sectors > 0xffffffffULL)	/* MBR 32-bit sector count */
		new_sectors = 0xffffffffULL;

	if (!mbr_only) {
		struct stat st;
		if (stat(disk, &st) == 0 && S_ISBLK(st.st_mode))
			is_blk = 1;
	}

	if (new_sectors > old_size) {
		put_le32(e + 12, (uint32_t)new_sectors);
		if (pwrite(fd, mbr, sizeof(mbr), 0) != (ssize_t)sizeof(mbr) ||
		    fsync(fd) != 0) {
			fprintf(stderr, "growroot: writing MBR on %s: %s\n",
				disk, strerror(errno));
			close(fd);
			return 2;
		}
		if (mbr_only) {
			printf("growroot: %s p%d: %u -> %llu sectors\n",
			       disk, pno, old_size,
			       (unsigned long long)new_sectors);
			close(fd);
			return 0;
		}
		if (is_blk) {
			struct blkpg_partition bp;
			struct blkpg_ioctl_arg arg;

			/* Tell the running kernel about the new size. */
			memset(&bp, 0, sizeof(bp));
			bp.start = (long long)old_start * 512LL;
			bp.length = (long long)new_sectors * 512LL;
			bp.pno = pno;
			memset(&arg, 0, sizeof(arg));
			arg.op = BLKPG_RESIZE_PARTITION;
			arg.datalen = (int)sizeof(bp);
			arg.data = &bp;
			if (ioctl(fd, BLKPG, &arg) != 0) {
				fprintf(stderr,
					"growroot: BLKPG_RESIZE_PARTITION on %s: %s (next boot will finish)\n",
					disk, strerror(errno));
				close(fd);
				/* MBR is already updated; next boot sees p2 full size. */
				return 1;
			}
		}
		printf("growroot: %s: partition expanded to %llu MiB\n",
		       part ? part : disk,
		       (unsigned long long)(new_sectors / 2048));
		fflush(stdout);
	}
	close(fd);

	if (mbr_only)
		return 0;

	if (part) {
		struct stat pst;
		uint64_t part_bytes = new_sectors * 512ULL;
		uint64_t fs_blocks = 0, fs_bsize = 0;
		int pfd;

		if (stat(part, &pst) == 0 && S_ISBLK(pst.st_mode)) {
			pfd = open(part, O_RDONLY);
			if (pfd >= 0) {
				uint64_t actual = 0;
				if (device_bytes(pfd, &actual) == 0)
					part_bytes = actual;
				close(pfd);
			}
		}
		if (ext4_geometry(part, &fs_blocks, &fs_bsize) == 0) {
			uint64_t max_blocks = part_bytes / fs_bsize;
			if (fs_blocks >= max_blocks) {
				/* Nothing left to do: keep quiet on later boots. */
				return 0;
			}
			printf("growroot: resizing ext4 on %s (%llu -> %llu blocks)\n",
			       part, (unsigned long long)fs_blocks,
			       (unsigned long long)max_blocks);
			fflush(stdout);
			execl("/usr/sbin/resize2fs", "resize2fs", part,
			      (char *)NULL);
			fprintf(stderr, "growroot: exec resize2fs: %s\n",
				strerror(errno));
			return 2;
		}
		fprintf(stderr, "growroot: %s is not an ext4 filesystem, not resizing\n",
			part);
	}
	return 0;
}

int main(int argc, char **argv)
{
	char disk[PATH_MAX], part[PATH_MAX];
	int partno = 0;

	/* Offline unit test: growroot --mbr-only <disk-image> <partno> */
	if (argc == 4 && strcmp(argv[1], "--mbr-only") == 0) {
		int pno = atoi(argv[3]);
		if (pno < 1 || pno > 4)
			return 2;
		return grow_disk(argv[2], pno, NULL, 1) == 0 ? 0 : 1;
	}
	if (argc != 1) {
		fprintf(stderr, "usage: growroot\n");
		return 2;
	}
	if (detect_root_partition(disk, sizeof(disk), part, sizeof(part),
				  &partno) != 0)
		return 0; /* initramfs or unsupported root: nothing to do */
	return grow_disk(disk, partno, part, 0) == 0 ? 0 : 1;
}
