#include "terminal.h"
#include <errno.h>
#include <glib-unix.h>
#include <pty.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define PAD 2

typedef struct {
    JetCallbacks callbacks;
    void *data;
    int fd, cell_width, cell_height;
    JetCell *cells;
    int cols, rows, cursor_x, cursor_y, cursor_visible;
    uint32_t paper, cursor;
    PangoFontDescription *font;
    GtkIMContext *input;
} Terminal;

static Terminal *terminal_of(GtkWidget *widget) { return g_object_get_data(G_OBJECT(widget), "jet"); }

static void set_color(cairo_t *cairo, uint32_t color) {
    cairo_set_source_rgb(cairo, (color >> 16 & 0xff) / 255.0, (color >> 8 & 0xff) / 255.0, (color & 0xff) / 255.0);
}

static void draw(GtkDrawingArea *area, cairo_t *cairo, int width, int height, gpointer data) {
    Terminal *t = data;
    set_color(cairo, t->paper);
    cairo_paint(cairo);
    PangoLayout *layout = pango_cairo_create_layout(cairo);
    for (int y = 0; y < t->rows; y++) {
        for (int x = 0; x < t->cols; x++) {
            JetCell cell = t->cells[y * t->cols + x];
            int left = PAD + x * t->cell_width, top = PAD + y * t->cell_height;
            int at_cursor = t->cursor_visible && x == t->cursor_x && y == t->cursor_y;
            if (cell.has_bg || at_cursor) {
                set_color(cairo, at_cursor ? t->cursor : cell.bg);
                cairo_rectangle(cairo, left, top, t->cell_width, t->cell_height);
                cairo_fill(cairo);
            }
            if (cell.codepoint <= 32) continue;
            char text[8] = {0};
            g_unichar_to_utf8(cell.codepoint, text);
            pango_font_description_set_weight(t->font, cell.bold ? PANGO_WEIGHT_BOLD : PANGO_WEIGHT_NORMAL);
            pango_font_description_set_style(t->font, cell.italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL);
            pango_layout_set_font_description(layout, t->font);
            pango_layout_set_text(layout, text, -1);
            set_color(cairo, at_cursor ? t->paper : cell.fg);
            cairo_move_to(cairo, left, top);
            pango_cairo_show_layout(cairo, layout);
            if (cell.underline) {
                cairo_rectangle(cairo, left, top + t->cell_height - 1, t->cell_width, 1);
                cairo_fill(cairo);
            }
        }
    }
    g_object_unref(layout);
}

static gboolean readable(gint fd, GIOCondition condition, gpointer data) {
    Terminal *t = data;
    uint8_t buffer[65536];
    ssize_t count = read(fd, buffer, sizeof buffer);
    if (count < 0 && (errno == EINTR || errno == EAGAIN)) return G_SOURCE_CONTINUE;
    if (count <= 0) return G_SOURCE_REMOVE;
    t->callbacks.output(t->data, buffer, (size_t)count);
    return G_SOURCE_CONTINUE;
}

static void start_shell(Terminal *t, int cols, int rows) {
    struct winsize size = { .ws_row = rows, .ws_col = cols };
    pid_t child = forkpty(&t->fd, NULL, NULL, &size);
    if (child == 0) {
        const char *shell = getenv("SHELL"), *home = getenv("HOME");
        if (!shell) shell = "/bin/bash";
        setenv("TERM", "xterm-256color", 1);
        setenv("COLORTERM", "truecolor", 1);
        setenv("TERM_PROGRAM", "jet", 1);
        if (home && chdir(home) != 0) { /* stays where it is */ }
        execl(shell, shell, "-l", (char *)NULL);
        _exit(127);
    }
    if (child > 0) g_unix_fd_add(t->fd, G_IO_IN | G_IO_HUP, readable, t);
}

static void resized(GtkDrawingArea *area, int width, int height, gpointer data) {
    Terminal *t = data;
    int cols = (width - 2 * PAD) / t->cell_width, rows = (height - 2 * PAD) / t->cell_height;
    if (cols < 2 || rows < 2) return;
    t->callbacks.size(t->data, cols, rows);
    if (t->fd < 0) {
        start_shell(t, cols, rows);
    } else {
        struct winsize size = { .ws_row = rows, .ws_col = cols };
        ioctl(t->fd, TIOCSWINSZ, &size);
    }
}

static gboolean key_pressed(GtkEventControllerKey *keys, guint keyval, guint code, GdkModifierType state, gpointer data) {
    Terminal *t = data;
    return t->callbacks.key(t->data, keyval, state);
}

static void committed(GtkIMContext *input, const char *text, gpointer data) {
    Terminal *t = data;
    t->callbacks.text(t->data, text);
}

static void clicked(GtkGestureClick *click, int presses, double x, double y, gpointer widget) {
    gtk_widget_grab_focus(GTK_WIDGET(widget));
}

static void appeared(GtkWidget *widget, gpointer data) { gtk_widget_grab_focus(widget); }

GtkWidget *jet_terminal_new(JetCallbacks callbacks, void *data) {
    Terminal *t = g_new0(Terminal, 1);
    t->callbacks = callbacks;
    t->data = data;
    t->fd = -1;
    t->font = pango_font_description_from_string("Monospace 11");

    GtkWidget *widget = gtk_drawing_area_new();
    g_object_set_data(G_OBJECT(widget), "jet", t);
    PangoLayout *layout = gtk_widget_create_pango_layout(widget, "M");
    pango_layout_set_font_description(layout, t->font);
    pango_layout_get_pixel_size(layout, &t->cell_width, &t->cell_height);
    g_object_unref(layout);

    gtk_widget_set_focusable(widget, TRUE);
    gtk_widget_set_hexpand(widget, TRUE);
    gtk_widget_set_vexpand(widget, TRUE);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(widget), draw, t, NULL);
    g_signal_connect(widget, "resize", G_CALLBACK(resized), t);
    g_signal_connect(widget, "map", G_CALLBACK(appeared), NULL);

    t->input = gtk_im_multicontext_new();
    gtk_im_context_set_client_widget(t->input, widget);
    g_signal_connect(t->input, "commit", G_CALLBACK(committed), t);
    GtkEventController *keys = gtk_event_controller_key_new();
    gtk_event_controller_key_set_im_context(GTK_EVENT_CONTROLLER_KEY(keys), t->input);
    g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), t);
    gtk_widget_add_controller(widget, keys);
    GtkGesture *click = gtk_gesture_click_new();
    g_signal_connect(click, "pressed", G_CALLBACK(clicked), widget);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(click));
    return widget;
}

void jet_terminal_show(GtkWidget *widget, const JetCell *cells, int cols, int rows,
                       int cursor_x, int cursor_y, int cursor_visible, uint32_t paper, uint32_t cursor) {
    Terminal *t = terminal_of(widget);
    t->cells = g_renew(JetCell, t->cells, cols * rows);
    memcpy(t->cells, cells, sizeof(JetCell) * cols * rows);
    t->cols = cols;
    t->rows = rows;
    t->cursor_x = cursor_x;
    t->cursor_y = cursor_y;
    t->cursor_visible = cursor_visible;
    t->paper = paper;
    t->cursor = cursor;
    gtk_widget_queue_draw(widget);
}

void jet_terminal_write(GtkWidget *widget, const uint8_t *bytes, size_t count) {
    Terminal *t = terminal_of(widget);
    while (t->fd >= 0 && count > 0) {
        ssize_t written = write(t->fd, bytes, count);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return;
        bytes += written;
        count -= (size_t)written;
    }
}
