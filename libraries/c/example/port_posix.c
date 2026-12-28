/* Copyright (c) 2026 Lukas Brinias
 * SPDX-License-Identifier: MIT
 *
 * port.h on Linux and others with these ioctls. */
#define _DEFAULT_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

#include "port.h"

#define SLICE_MS 50     /* how often port_read looks for Ctrl+C */

struct port {
    int fd;
};

static volatile sig_atomic_t interrupted;

static void on_interrupt(int signal_number) {
    (void)signal_number;
    interrupted = 1;
}

bool port_interrupted(void) {
    return interrupted != 0;
}

void port_clear_interrupt(void) {
    interrupted = 0;
}

static bool configure(int fd) {
    struct termios settings;
    int rts = TIOCM_RTS, dtr = TIOCM_DTR;

    if (tcgetattr(fd, &settings) != 0) {
        return false;
    }
    settings.c_iflag = 0;                       /* bytes as they are, no XON/XOFF */
    settings.c_oflag = 0;
    settings.c_lflag = 0;
    settings.c_cflag = CS8 | CREAD | CLOCAL;    /* 8N1, no RTS/CTS or modem lines */
    settings.c_cc[VMIN] = 0;                    /* a read takes what is there */
    settings.c_cc[VTIME] = 0;
    cfsetispeed(&settings, B115200);
    cfsetospeed(&settings, B115200);

    /* Opening raised DTR. */
    return tcsetattr(fd, TCSANOW, &settings) == 0 && ioctl(fd, TIOCMBIS, &rts) == 0 && ioctl(fd, TIOCMBIC, &dtr) == 0;
}

port *port_open(const char *name) {
    int fd = open(name, O_RDWR | O_NOCTTY | O_NONBLOCK);    /* not waiting for carrier */
    if (fd < 0) {
        fprintf(stderr, "cannot open %s: %s\n", name, strerror(errno));
        return NULL;
    }
    struct sigaction action = { 0 };
    action.sa_handler = on_interrupt;

    port *p = malloc(sizeof *p);
    if (!p || !configure(fd) || fcntl(fd, F_SETFL, 0) != 0 || sigaction(SIGINT, &action, NULL) != 0) {
        fprintf(stderr, "cannot set up %s: %s\n", name, strerror(errno));
        close(fd);
        free(p);
        return NULL;
    }
    p->fd = fd;
    return p;
}

bool port_write(port *p, const uint8_t *bytes, size_t length) {
    while (length > 0) {
        ssize_t written = write(p->fd, bytes, length);
        if (written < 0 && errno != EINTR) {
            return false;
        }
        if (written > 0) {
            bytes += written;
            length -= (size_t)written;
        }
    }
    return true;
}

int port_read(port *p, uint8_t *bytes, size_t capacity, uint32_t wait_ms) {
    for (uint32_t waited = 0; waited < wait_ms && !port_interrupted(); waited += SLICE_MS) {
        struct pollfd ready = { p->fd, POLLIN, 0 };
        int got = poll(&ready, 1, SLICE_MS);
        if (got < 0 && errno != EINTR) {
            return -1;
        }
        if (got > 0) {
            ssize_t n = read(p->fd, bytes, capacity);
            if (n > 0) {
                return (int)n;
            }
            if (n == 0 || errno != EINTR) {
                return -1;          /* ready but nothing there: unplugged */
            }
        }
    }
    return 0;
}

void port_close(port *p) {
    close(p->fd);
    free(p);
}
