#define _GNU_SOURCE  // dladdr
#include <dlfcn.h>
#include <ghostty.h>

#include "GlassmuxGtkShims.h"

const char *glassmux_libghostty_path(void) {
  Dl_info info;
  if (!dladdr((const void *)ghostty_init, &info)) return NULL;
  return info.dli_fname;
}
