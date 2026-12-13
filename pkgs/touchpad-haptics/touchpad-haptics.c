// Read or set the click strength of the haptic touchpad (Elan 04F3:3358).
// Windows' "touchpad haptic feedback intensity" slider writes the same value:
// the haptic intensity usage (0x0E:0x23, 0-100) in feature report 65.
// Without it the firmware keeps its own default, as Windows does until the
// slider is moved. The firmware answers a read of this report with garbage,
// so the value can only be set.
//
//   slu-touchpad-haptics <0-100>
#include <dirent.h>
#include <fcntl.h>
#include <linux/hidraw.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define HID_ID "HID_ID=0018:000004F3:00003358"
#define REPORT_ID 65

static int find_hidraw(char *path, size_t len)
{
	DIR *dir = opendir("/sys/class/hidraw");
	struct dirent *e;
	char uevent[512], line[256];

	if (!dir)
		return -1;
	while ((e = readdir(dir))) {
		if (strncmp(e->d_name, "hidraw", 6))
			continue;
		snprintf(uevent, sizeof(uevent), "/sys/class/hidraw/%s/device/uevent", e->d_name);
		FILE *f = fopen(uevent, "r");
		if (!f)
			continue;
		int match = 0;
		while (fgets(line, sizeof(line), f))
			if (!strncmp(line, HID_ID, strlen(HID_ID)))
				match = 1;
		fclose(f);
		if (match) {
			snprintf(path, len, "/dev/%s", e->d_name);
			closedir(dir);
			return 0;
		}
	}
	closedir(dir);
	return -1;
}

int main(int argc, char **argv)
{
	char path[64], *end;
	unsigned char buf[3] = { REPORT_ID };
	long v = argc == 2 ? strtol(argv[1], &end, 10) : -1;

	if (argc != 2 || *end || v < 0 || v > 100) {
		fprintf(stderr, "usage: %s <0-100>\n", argv[0]);
		return 2;
	}
	if (find_hidraw(path, sizeof(path))) {
		fprintf(stderr, "touchpad (%s) not found\n", HID_ID + 7);
		return 1;
	}
	int fd = open(path, O_RDWR);
	if (fd < 0) {
		perror(path);
		return 1;
	}
	buf[1] = v & 0xff;
	buf[2] = v >> 8;
	if (ioctl(fd, HIDIOCSFEATURE(sizeof(buf)), buf) < 0) {
		perror("set feature report");
		return 1;
	}
	return 0;
}
