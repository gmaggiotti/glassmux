#include "GlassmuxGtkShims.h"

#include <ghostty.h>
#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/wayland/gdkwayland.h>
#endif
#ifdef GDK_WINDOWING_X11
#include <gdk/x11/gdkx.h>
#endif

#define GLASSMUX_TYPE_TERMINAL_VIEW (glassmux_terminal_view_get_type())
G_DECLARE_FINAL_TYPE(GlassmuxTerminalView,
                     glassmux_terminal_view,
                     GLASSMUX,
                     TERMINAL_VIEW,
                     GtkWidget)

struct _GlassmuxTerminalView {
  GtkWidget parent_instance;
  GdkTexture *texture;
  glassmux_terminal_resize_cb resize_cb;
  void *resize_userdata;
  // The GdkSurface we watch for scale changes while realized.
  GdkSurface *watched_surface;
  gulong scale_handler;
};

G_DEFINE_FINAL_TYPE(GlassmuxTerminalView, glassmux_terminal_view, GTK_TYPE_WIDGET)

// The surface's real (possibly fractional) scale. gtk_widget_get_scale_factor
// rounds up, which would make libghostty render at the wrong size.
static double view_scale(GtkWidget *widget) {
  GtkNative *native = gtk_widget_get_native(widget);
  GdkSurface *surface = native ? gtk_native_get_surface(native) : NULL;
  return surface ? gdk_surface_get_scale(surface) : gtk_widget_get_scale_factor(widget);
}

static void view_snapshot(GtkWidget *widget, GtkSnapshot *snapshot) {
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(widget);
  if (!self->texture) return;

  // One texel per device pixel: size the texture in CSS pixels from its
  // pixel size, not from the widget, so a resize in flight doesn't stretch.
  double scale = view_scale(widget);
  float width = gdk_texture_get_width(self->texture) / scale;
  float height = gdk_texture_get_height(self->texture) / scale;

  // OpenGL frames are bottom-up; GTK's origin is the top left.
  gtk_snapshot_save(snapshot);
  gtk_snapshot_translate(snapshot, &GRAPHENE_POINT_INIT(0, height));
  gtk_snapshot_scale(snapshot, 1, -1);
  gtk_snapshot_append_texture(snapshot, self->texture, &GRAPHENE_RECT_INIT(0, 0, width, height));
  gtk_snapshot_restore(snapshot);
}

static void report_size(GlassmuxTerminalView *self) {
  GtkWidget *widget = GTK_WIDGET(self);
  int width = gtk_widget_get_width(widget);
  int height = gtk_widget_get_height(widget);
  if (!self->resize_cb || width <= 0 || height <= 0) return;
  double scale = view_scale(widget);
  self->resize_cb(self->resize_userdata, (int)(width * scale), (int)(height * scale), scale);
}

// Moving the window to a monitor with another scale changes no allocation,
// so size_allocate alone would leave libghostty at the old scale.
static void on_scale_changed(GObject *surface, GParamSpec *pspec, gpointer data) {
  (void)surface;
  (void)pspec;
  report_size(GLASSMUX_TERMINAL_VIEW(data));
  gtk_widget_queue_draw(GTK_WIDGET(data));
}

static void view_realize(GtkWidget *widget) {
  GTK_WIDGET_CLASS(glassmux_terminal_view_parent_class)->realize(widget);
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(widget);
  GtkNative *native = gtk_widget_get_native(widget);
  GdkSurface *surface = native ? gtk_native_get_surface(native) : NULL;
  if (!surface) return;
  self->watched_surface = g_object_ref(surface);
  self->scale_handler =
      g_signal_connect(surface, "notify::scale", G_CALLBACK(on_scale_changed), self);
}

static void view_unrealize(GtkWidget *widget) {
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(widget);
  if (self->watched_surface) {
    g_clear_signal_handler(&self->scale_handler, self->watched_surface);
    g_clear_object(&self->watched_surface);
  }
  GTK_WIDGET_CLASS(glassmux_terminal_view_parent_class)->unrealize(widget);
}

static void view_size_allocate(GtkWidget *widget, int width, int height, int baseline) {
  GTK_WIDGET_CLASS(glassmux_terminal_view_parent_class)
      ->size_allocate(widget, width, height, baseline);
  report_size(GLASSMUX_TERMINAL_VIEW(widget));
}

static void view_dispose(GObject *object) {
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(object);
  g_clear_object(&self->texture);
  G_OBJECT_CLASS(glassmux_terminal_view_parent_class)->dispose(object);
}

static void glassmux_terminal_view_class_init(GlassmuxTerminalViewClass *klass) {
  G_OBJECT_CLASS(klass)->dispose = view_dispose;
  GtkWidgetClass *widget_class = GTK_WIDGET_CLASS(klass);
  widget_class->snapshot = view_snapshot;
  widget_class->size_allocate = view_size_allocate;
  widget_class->realize = view_realize;
  widget_class->unrealize = view_unrealize;
}

static void glassmux_terminal_view_init(GlassmuxTerminalView *self) {
  GtkWidget *widget = GTK_WIDGET(self);
  gtk_widget_set_focusable(widget, TRUE);
  gtk_widget_set_hexpand(widget, TRUE);
  gtk_widget_set_vexpand(widget, TRUE);
}

void *glassmux_terminal_view_new(void) {
  return g_object_new(GLASSMUX_TYPE_TERMINAL_VIEW, NULL);
}

void glassmux_terminal_view_set_resize_callback(void *view,
                                                glassmux_terminal_resize_cb cb,
                                                void *userdata) {
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(view);
  self->resize_cb = cb;
  self->resize_userdata = userdata;
}

// A frame kept alive for as long as GTK holds its texture.
typedef struct {
  ghostty_frame_s frame;
} HeldFrame;

static void held_frame_free(gpointer data) {
  HeldFrame *held = data;
  ghostty_frame_free(&held->frame);
  g_free(held);
}

static GdkTexture *dmabuf_texture(GtkWidget *widget, HeldFrame *held) {
  const ghostty_frame_s *f = &held->frame;
  GdkDmabufTextureBuilder *builder = gdk_dmabuf_texture_builder_new();
  gdk_dmabuf_texture_builder_set_display(builder, gtk_widget_get_display(widget));
  gdk_dmabuf_texture_builder_set_width(builder, f->width);
  gdk_dmabuf_texture_builder_set_height(builder, f->height);
  gdk_dmabuf_texture_builder_set_fourcc(builder, f->fourcc);
  gdk_dmabuf_texture_builder_set_modifier(builder, f->modifier);
  gdk_dmabuf_texture_builder_set_premultiplied(builder, f->premultiplied);
  gdk_dmabuf_texture_builder_set_n_planes(builder, f->n_planes);
  for (unsigned i = 0; i < f->n_planes; i++) {
    gdk_dmabuf_texture_builder_set_fd(builder, i, f->fds[i]);
    gdk_dmabuf_texture_builder_set_offset(builder, i, f->offsets[i]);
    gdk_dmabuf_texture_builder_set_stride(builder, i, f->strides[i]);
  }

  // GTK borrows the fds; held_frame_free closes them when it's done.
  // On failure GTK doesn't call the destroy function, so the caller frees.
  GError *error = NULL;
  GdkTexture *texture = gdk_dmabuf_texture_builder_build(builder, held_frame_free, held, &error);
  g_object_unref(builder);
  if (!texture) {
    g_warning("glassmux: couldn't import a DMA-BUF frame (%s); switching to CPU frames",
              error ? error->message : "unknown error");
    g_clear_error(&error);
  }
  return texture;
}

static GdkTexture *memory_texture(HeldFrame *held) {
  const ghostty_frame_s *f = &held->frame;
  GBytes *bytes = g_bytes_new_with_free_func(f->pixels, f->pixels_len, held_frame_free, held);
  GdkTexture *texture = gdk_memory_texture_new((int)f->width, (int)f->height,
                                               GDK_MEMORY_R8G8B8A8_PREMULTIPLIED, bytes,
                                               (gsize)f->width * 4);
  g_bytes_unref(bytes);
  return texture;
}

bool glassmux_terminal_view_present(void *view, const void *frame) {
  GlassmuxTerminalView *self = GLASSMUX_TERMINAL_VIEW(view);
  HeldFrame *held = g_new(HeldFrame, 1);
  held->frame = *(const ghostty_frame_s *)frame;

  GdkTexture *texture = NULL;
  if (held->frame.kind == GHOSTTY_FRAME_DMABUF) {
    texture = dmabuf_texture(GTK_WIDGET(self), held);
    if (!texture) {
      held_frame_free(held);
      return false;
    }
  } else {
    texture = memory_texture(held);
  }

  // Say once which path is in use; it's the first thing to check when a
  // terminal is slow or blank on some GPU.
  static int logged_kind = -1;
  if (logged_kind != (int)held->frame.kind) {
    logged_kind = (int)held->frame.kind;
    g_message("glassmux: presenting %s frames",
              held->frame.kind == GHOSTTY_FRAME_DMABUF ? "DMA-BUF" : "CPU");
  }

  g_clear_object(&self->texture);
  self->texture = texture;
  gtk_widget_queue_draw(GTK_WIDGET(self));
  return true;
}

void *glassmux_gdk_egl_display(void) {
  GdkDisplay *display = gdk_display_get_default();
  if (!display) return NULL;
#ifdef GDK_WINDOWING_WAYLAND
  if (GDK_IS_WAYLAND_DISPLAY(display)) return gdk_wayland_display_get_egl_display(display);
#endif
#ifdef GDK_WINDOWING_X11
  // GTK deprecated its X11 backend's accessors without replacements. X11 is
  // best effort (see LINUX_APP_PLAN.md); Wayland is the target.
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  if (GDK_IS_X11_DISPLAY(display)) return gdk_x11_display_get_egl_display(display);
  G_GNUC_END_IGNORE_DEPRECATIONS
#endif
  return NULL;
}
