#include "TunDevice.h"
#include <net/if_utun.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/sys_domain.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

int clashit_utun_open(char *name, unsigned capacity) {
    if (name == NULL || capacity == 0) return -1;
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0) return -1;
    struct ctl_info info = {0};
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof(info.ctl_name));
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || ioctl(fd, CTLIOCGINFO, &info) < 0) goto fail;
    struct sockaddr_ctl address = {0};
    address.sc_len = sizeof(address);
    address.sc_family = AF_SYSTEM;
    address.ss_sysaddr = AF_SYS_CONTROL;
    address.sc_id = info.ctl_id;
    // Unit zero asks the kernel for an available interface.
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) < 0) goto fail;
    socklen_t size = capacity;
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &size) < 0) goto fail;
    name[capacity - 1] = '\0';
    return fd;
fail:
    close(fd);
    return -1;
}
