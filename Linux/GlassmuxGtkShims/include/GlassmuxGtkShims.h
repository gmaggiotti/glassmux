// The few pieces of the Linux UI that Swift can't express through the GTK
// binding: a GtkWidget subclass (GObject class setup is C macros), and the
// DMA-BUF texture builder with its C destroy callbacks.
//
// Pointers are void * on purpose: Swift sees GTK through swift-cross-ui's
// CGtk module and Ghostty through CLibghostty, and declaring their types
// again here would give Swift a second, incompatible copy of each.
#ifndef GLASSMUX_GTK_SHIMS_H
#define GLASSMUX_GTK_SHIMS_H

#include <stdbool.h>

// Called on allocation with the widget's size in device pixels.
typedef void (*glassmux_terminal_resize_cb)(void *userdata,
                                            int width_px,
                                            int height_px,
                                            double scale);

// A focusable GtkWidget (returned as GtkWidget *) that draws the frames
// libghostty exports. It owns no Ghostty state.
void *glassmux_terminal_view_new(void);

void glassmux_terminal_view_set_resize_callback(void *view,
                                                glassmux_terminal_resize_cb cb,
                                                void *userdata);

// Shows a frame from ghostty_surface_take_frame (a ghostty_frame_s *).
// Takes ownership: the frame is freed when GTK lets go of its texture.
// Returns false if GTK couldn't import a DMA-BUF frame; the caller should
// report GHOSTTY_RENDERER_HEALTH_UNHEALTHY to get CPU frames instead.
bool glassmux_terminal_view_present(void *view, const void *frame);

// The default GdkDisplay's EGL display (an EGLDisplay), for
// ghostty_platform_linux_s, or NULL if GDK has none.
void *glassmux_gdk_egl_display(void);

// The path of the libghostty.so this process loaded, or NULL.
const char *glassmux_libghostty_path(void);

#endif
