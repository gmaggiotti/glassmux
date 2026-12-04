// Headless check of our Linux libghostty patch (patches/ghostty/): create a
// surface with GHOSTTY_PLATFORM_LINUX, wait for GHOSTTY_ACTION_RENDER, take
// frames, then report the presentation unhealthy and expect CPU frames.
// Run by Scripts/test-libghostty.sh. Ignores the user's Ghostty config.
#define _DEFAULT_SOURCE  // clock_gettime, usleep under -std=c11
#include <ghostty.h>
#include <stdatomic.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

static atomic_int renders;

static void wakeup(void *userdata) { (void)userdata; }

static bool action(ghostty_app_t app, ghostty_target_s target, ghostty_action_s action) {
  (void)app;
  (void)target;
  if (action.tag != GHOSTTY_ACTION_RENDER) return false;
  atomic_fetch_add(&renders, 1);
  return true;
}

static ghostty_clipboard_read_result_e read_clipboard(void *userdata, ghostty_clipboard_e c,
                                                      void *state, const char *const *mimes,
                                                      size_t n, bool partial) {
  (void)userdata, (void)c, (void)state, (void)mimes, (void)n, (void)partial;
  return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED;
}

static void confirm_read_clipboard(void *userdata, const ghostty_clipboard_confirm_s *c,
                                   void *state, ghostty_clipboard_request_e request) {
  (void)userdata, (void)c, (void)state, (void)request;
}

static void write_clipboard(void *userdata, ghostty_clipboard_e c,
                            const ghostty_clipboard_content_s *content, size_t n, bool confirm) {
  (void)userdata, (void)c, (void)content, (void)n, (void)confirm;
}

static double now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
  if (ghostty_init(argc, argv) != 0) {
    fprintf(stderr, "ghostty_init failed\n");
    return 1;
  }
  ghostty_config_t config = ghostty_config_new();
  ghostty_config_finalize(config);

  ghostty_runtime_config_s runtime = {0};
  runtime.wakeup_cb = wakeup;
  runtime.action_cb = action;
  runtime.read_clipboard_cb = read_clipboard;
  runtime.confirm_read_clipboard_cb = confirm_read_clipboard;
  runtime.write_clipboard_cb = write_clipboard;
  ghostty_app_t app = ghostty_app_new(&runtime, config);
  if (!app) {
    fprintf(stderr, "ghostty_app_new failed\n");
    return 1;
  }

  ghostty_surface_config_s surface_config = ghostty_surface_config_new();
  surface_config.platform_tag = GHOSTTY_PLATFORM_LINUX;
  surface_config.platform.egl.egl_display = NULL;  // surfaceless
  surface_config.scale_factor = 1.0;
  surface_config.command = "printf 'hello from glassmux\\n'; sleep 30";
  ghostty_surface_t surface = ghostty_surface_new(app, &surface_config);
  if (!surface) {
    fprintf(stderr, "ghostty_surface_new failed\n");
    return 1;
  }
  ghostty_surface_set_size(surface, 640, 320);

  // Without a GPU (CI), the renderer may only ever export CPU frames.
  int dmabuf = 0, memory = 0, wrong_size = 0;
  bool reported = false;
  double start = now();
  while (now() - start < 10.0 && memory < 3) {
    ghostty_app_tick(app);
    ghostty_frame_s frame;
    while (ghostty_surface_take_frame(surface, &frame)) {
      if (frame.width != 640 || frame.height != 320) wrong_size++;
      if (frame.kind == GHOSTTY_FRAME_DMABUF) {
        dmabuf++;
        if (frame.n_planes < 1 || frame.fds[0] < 0) wrong_size++;
      } else {
        memory++;
        if (!frame.pixels || frame.pixels_len < (size_t)frame.width * frame.height * 4)
          wrong_size++;
      }
      ghostty_frame_free(&frame);
      if (!reported) {
        ghostty_surface_report_presentation_health(surface, GHOSTTY_RENDERER_HEALTH_UNHEALTHY);
        reported = true;
      }
    }
    usleep(16000);
  }
  printf("renders=%d dmabuf=%d memory=%d bad=%d\n", atomic_load(&renders), dmabuf, memory,
         wrong_size);

  ghostty_surface_free(surface);
  ghostty_app_free(app);
  ghostty_config_free(config);

  if (atomic_load(&renders) == 0) fprintf(stderr, "✗ no GHOSTTY_ACTION_RENDER\n");
  if (memory == 0) fprintf(stderr, "✗ no CPU frames after reporting unhealthy\n");
  if (wrong_size) fprintf(stderr, "✗ %d malformed frames\n", wrong_size);
  return atomic_load(&renders) > 0 && memory > 0 && wrong_size == 0 ? 0 : 1;
}
