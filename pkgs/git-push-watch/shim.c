#define _POSIX_C_SOURCE 200809L

#include "api.h"

#include <limits.h>

int asw_curl_set_str(CURL *eh, CURLoption opt, const char *val) {
  return (int)curl_easy_setopt(eh, opt, val);
}

int asw_curl_set_long(CURL *eh, CURLoption opt, long val) {
  return (int)curl_easy_setopt(eh, opt, val);
}

int asw_curl_set_ptr(CURL *eh, CURLoption opt, void *val) {
  return (int)curl_easy_setopt(eh, opt, val);
}

int asw_curl_get_response_code(CURL *eh, long *code) {
  return (int)curl_easy_getinfo(eh, CURLINFO_RESPONSE_CODE, code);
}

int asw_curl_get_activesocket(CURL *eh, int *sock) {
  curl_socket_t s = CURL_SOCKET_BAD;
  CURLcode r = curl_easy_getinfo(eh, CURLINFO_ACTIVESOCKET, &s);
  if (r != CURLE_OK) {
    *sock = -1;
    return (int)r;
  }
  *sock = (s == CURL_SOCKET_BAD) ? -1 : (int)s;
  return (int)CURLE_OK;
}

int asw_curl_ws_recv(
    CURL *eh,
    void *buf,
    size_t buflen,
    size_t *nread,
    int *flags,
    int64_t *bytesleft
) {
  const struct curl_ws_frame *meta = NULL;
  *nread = 0;
  *flags = 0;
  *bytesleft = 0;
  CURLcode r = curl_ws_recv(eh, buf, buflen, nread, &meta);
  if (r == CURLE_OK && meta != NULL) {
    *flags = meta->flags;
    *bytesleft = (int64_t)meta->bytesleft;
  }
  return (int)r;
}

int asw_curl_ws_send(
    CURL *eh,
    const void *buf,
    size_t buflen,
    size_t *sent,
    unsigned int flags
) {
  *sent = 0;
  return (int)curl_ws_send(eh, buf, buflen, sent, 0, flags);
}

int asw_make_signalfd(void) {
  sigset_t mask;
  sigemptyset(&mask);
  sigaddset(&mask, SIGTERM);
  sigaddset(&mask, SIGINT);
  if (sigprocmask(SIG_BLOCK, &mask, NULL) < 0) return -1;
  return signalfd(-1, &mask, SFD_NONBLOCK | SFD_CLOEXEC);
}

int asw_drain_signalfd(int fd) {
  struct signalfd_siginfo info;
  int got = 0;
  for (;;) {
    ssize_t n = read(fd, &info, sizeof(info));
    if (n == (ssize_t)sizeof(info)) {
      got = 1;
      continue;
    }
    break;
  }
  return got;
}

void asw_unblock_signals(void) {
  sigset_t mask;
  sigemptyset(&mask);
  sigaddset(&mask, SIGTERM);
  sigaddset(&mask, SIGINT);
  sigprocmask(SIG_UNBLOCK, &mask, NULL);
}

int64_t asw_monotonic_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) < 0) return 0;
  return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

int asw_sdbus_get_u32(
    sd_bus *bus,
    const char *dest,
    const char *path,
    const char *iface,
    const char *prop,
    uint32_t *out
) {
  return sd_bus_get_property_trivial(bus, dest, path, iface, prop, NULL, 'u', out);
}

int asw_sdbus_read_u32(sd_bus_message *m, uint32_t *out) {
  return sd_bus_message_read(m, "u", out);
}

int asw_sdbus_read_bool(sd_bus_message *m, int *out) {
  return sd_bus_message_read(m, "b", out);
}

int asw_sdbus_read_name_owner_new(sd_bus_message *m) {
  const char *name = NULL;
  const char *old_owner = NULL;
  const char *new_owner = NULL;
  if (sd_bus_message_read(m, "sss", &name, &old_owner, &new_owner) <= 0) return 0;
  return (new_owner != NULL && new_owner[0] != '\0') ? 1 : 0;
}

static int mkdir_p(const char *dir, mode_t mode) {
  char buf[PATH_MAX];
  size_t len = strlen(dir);
  if (len == 0 || len >= sizeof(buf)) {
    errno = ENAMETOOLONG;
    return -1;
  }
  memcpy(buf, dir, len + 1);
  for (char *p = buf + 1; *p != '\0'; p++) {
    if (*p == '/') {
      *p = '\0';
      if (mkdir(buf, mode) < 0 && errno != EEXIST) return -1;
      *p = '/';
    }
  }
  if (mkdir(buf, mode) < 0 && errno != EEXIST) return -1;
  return 0;
}

int asw_atomic_write_file(const char *path, const char *data, size_t len) {
  char dir[PATH_MAX];
  char tmpl[PATH_MAX];
  const char *slash = strrchr(path, '/');
  if (slash != NULL) {
    size_t dlen = (size_t)(slash - path);
    if (dlen == 0) {
      strcpy(dir, "/");
    } else if (dlen >= sizeof(dir)) {
      errno = ENAMETOOLONG;
      return -1;
    } else {
      memcpy(dir, path, dlen);
      dir[dlen] = '\0';
      if (mkdir_p(dir, 0700) < 0) return -1;
    }
  } else {
    strcpy(dir, ".");
  }

  int n = snprintf(tmpl, sizeof(tmpl), "%s/.state.XXXXXX", dir);
  if (n < 0 || (size_t)n >= sizeof(tmpl)) {
    errno = ENAMETOOLONG;
    return -1;
  }

  int fd = mkstemp(tmpl);
  if (fd < 0) return -1;

  if (fchmod(fd, 0600) < 0) {
    close(fd);
    unlink(tmpl);
    return -1;
  }

  size_t written = 0;
  while (written < len) {
    ssize_t w = write(fd, data + written, len - written);
    if (w < 0) {
      if (errno == EINTR) continue;
      close(fd);
      unlink(tmpl);
      return -1;
    }
    written += (size_t)w;
  }

  if (fsync(fd) < 0) {
    close(fd);
    unlink(tmpl);
    return -1;
  }
  if (close(fd) < 0) {
    unlink(tmpl);
    return -1;
  }
  if (rename(tmpl, path) < 0) {
    unlink(tmpl);
    return -1;
  }
  return 0;
}
