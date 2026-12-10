// A GtkWidget that places its children wherever Swift says, so a
// workspace's terminals all stay children of one widget and a split or close
// only moves them (ARCHITECTURE.md: never re-parent terminal views).
#include "GlassmuxGtkShims.h"

#include <gtk/gtk.h>

#define GLASSMUX_TYPE_PANE_CONTAINER (glassmux_pane_container_get_type())
G_DECLARE_FINAL_TYPE(GlassmuxPaneContainer,
                     glassmux_pane_container,
                     GLASSMUX,
                     PANE_CONTAINER,
                     GtkWidget)

struct _GlassmuxPaneContainer {
  GtkWidget parent_instance;
  glassmux_container_layout_cb layout_cb;
  void *layout_userdata;
};

G_DEFINE_FINAL_TYPE(GlassmuxPaneContainer, glassmux_pane_container, GTK_TYPE_WIDGET)

// Asks for nothing: the window's size decides the panes' sizes, never the
// other way around.
static void container_measure(GtkWidget *widget,
                              GtkOrientation orientation,
                              int for_size,
                              int *minimum,
                              int *natural,
                              int *minimum_baseline,
                              int *natural_baseline) {
  (void)widget;
  (void)orientation;
  (void)for_size;
  *minimum = 0;
  *natural = 0;
  *minimum_baseline = -1;
  *natural_baseline = -1;
}

static void container_size_allocate(GtkWidget *widget, int width, int height, int baseline) {
  (void)baseline;
  GlassmuxPaneContainer *self = GLASSMUX_PANE_CONTAINER(widget);
  if (self->layout_cb) self->layout_cb(self->layout_userdata, width, height);
}

static void container_dispose(GObject *object) {
  GtkWidget *child;
  while ((child = gtk_widget_get_first_child(GTK_WIDGET(object))) != NULL) {
    gtk_widget_unparent(child);
  }
  G_OBJECT_CLASS(glassmux_pane_container_parent_class)->dispose(object);
}

static void glassmux_pane_container_class_init(GlassmuxPaneContainerClass *klass) {
  G_OBJECT_CLASS(klass)->dispose = container_dispose;
  GtkWidgetClass *widget_class = GTK_WIDGET_CLASS(klass);
  widget_class->measure = container_measure;
  widget_class->size_allocate = container_size_allocate;
  gtk_widget_class_set_css_name(widget_class, "glassmux-panes");
}

static void glassmux_pane_container_init(GlassmuxPaneContainer *self) {
  GtkWidget *widget = GTK_WIDGET(self);
  gtk_widget_set_hexpand(widget, TRUE);
  gtk_widget_set_vexpand(widget, TRUE);
  // Panes may be laid out past a divider being dragged; never draw there.
  gtk_widget_set_overflow(widget, GTK_OVERFLOW_HIDDEN);
}

void *glassmux_pane_container_new(glassmux_container_layout_cb cb, void *userdata) {
  GlassmuxPaneContainer *self = g_object_new(GLASSMUX_TYPE_PANE_CONTAINER, NULL);
  self->layout_cb = cb;
  self->layout_userdata = userdata;
  return self;
}

void glassmux_pane_container_set_userdata(void *container, void *userdata) {
  GLASSMUX_PANE_CONTAINER(container)->layout_userdata = userdata;
}

void glassmux_pane_container_add(void *container, void *child) {
  gtk_widget_set_parent(GTK_WIDGET(child), GTK_WIDGET(container));
}

void glassmux_pane_container_remove(void *child) {
  gtk_widget_unparent(GTK_WIDGET(child));
}

void glassmux_pane_container_raise(void *child) {
  GtkWidget *widget = GTK_WIDGET(child);
  GtkWidget *parent = gtk_widget_get_parent(widget);
  if (parent && gtk_widget_get_last_child(parent) != widget) {
    gtk_widget_insert_before(widget, parent, NULL);
  }
}

void glassmux_pane_container_place(void *child, int x, int y, int width, int height) {
  GtkWidget *widget = GTK_WIDGET(child);
  if (!gtk_widget_get_visible(widget)) return;
  // GTK wants every child measured before it's allocated.
  int minimum_width, minimum_height;
  gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum_width, NULL, NULL, NULL);
  gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &minimum_height, NULL, NULL, NULL);
  GtkAllocation allocation = {
      .x = x,
      .y = y,
      .width = MAX(width, minimum_width),
      .height = MAX(height, minimum_height),
  };
  gtk_widget_size_allocate(widget, &allocation, -1);
}
