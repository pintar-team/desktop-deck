#include "CVNC.h"
#include <libproc.h>
#include <stdio.h>
#include <unistd.h>

/* This standalone, single-threaded check owns no other changing descriptors.
   The lowest reusable fd alone would miss a leak of the pipe's write end. */
static int open_fds(void) {
    struct proc_fdinfo entries[256];
    int bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, entries, sizeof(entries));
    if (bytes <= 0 || bytes >= (int)sizeof(entries)) return -1;
    return bytes / (int)sizeof(entries[0]);
}

int main(void) {
    int baseline = open_fds();
    if (baseline < 0) return 1;
    for (int i = 1; i <= 1024; ++i) {
        DeckVNC *client = deck_vnc_create();
        if (!client) return 1;
        deck_vnc_wake(client);
        if (i % 2) deck_vnc_interrupt(client);
        deck_vnc_free(client);
        int current = open_fds();
        if (current != baseline) {
            fprintf(stderr, "VNC teardown #%d: open fds changed from %d to %d\n",
                    i, baseline, current);
            return 1;
        }
    }
    printf("VNC teardown: 1024 cycles, open fds stable at %d\n", baseline);
    return 0;
}
