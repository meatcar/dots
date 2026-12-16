#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <systemd/sd-bus.h>
#include <systemd/sd-event.h>

int register_screensaver(sd_bus *bus, const char *path, const char *interface, void *data);
