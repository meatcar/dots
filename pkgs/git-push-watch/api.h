#include <curl/curl.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/signalfd.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <systemd/sd-bus.h>
#include <time.h>
#include <unistd.h>

int asw_curl_set_str(CURL *eh, CURLoption opt, const char *val);
int asw_curl_set_long(CURL *eh, CURLoption opt, long val);
int asw_curl_set_ptr(CURL *eh, CURLoption opt, void *val);
int asw_curl_get_response_code(CURL *eh, long *code);
int asw_curl_get_activesocket(CURL *eh, int *sock);
int asw_curl_ws_recv(
    CURL *eh,
    void *buf,
    size_t buflen,
    size_t *nread,
    int *flags,
    int64_t *bytesleft
);
int asw_curl_ws_send(
    CURL *eh,
    const void *buf,
    size_t buflen,
    size_t *sent,
    unsigned int flags
);

int asw_make_signalfd(void);
int asw_drain_signalfd(int fd);
void asw_unblock_signals(void);
int64_t asw_monotonic_ms(void);

int asw_sdbus_get_u32(
    sd_bus *bus,
    const char *dest,
    const char *path,
    const char *iface,
    const char *prop,
    uint32_t *out
);
int asw_sdbus_read_u32(sd_bus_message *m, uint32_t *out);
int asw_sdbus_read_bool(sd_bus_message *m, int *out);
int asw_sdbus_read_name_owner_new(sd_bus_message *m);

int asw_atomic_write_file(const char *path, const char *data, size_t len);
