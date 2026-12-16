#include "api.h"

// sd_bus_vtable uses C bitfields and must be defined with systemd's macros.
extern int get_active(sd_bus_message *, void *, sd_bus_error *);
extern int lock_session(sd_bus_message *, void *, sd_bus_error *);

static const sd_bus_vtable vtable[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("GetActive", "", "b", get_active, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Lock", "", "", lock_session, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_SIGNAL("ActiveChanged", "b", 0),
    SD_BUS_VTABLE_END
};

int register_screensaver(sd_bus *bus, const char *path, const char *interface, void *data) {
    return sd_bus_add_object_vtable(bus, NULL, path, interface, vtable, data);
}
