// The GTK widget a terminal is drawn in, and the shell behind it. It knows
// nothing of escape sequences: the Swift side feeds those to Ghostty.
#include <gtk/gtk.h>
#include <stdint.h>

/// One cell to draw. Colours are 0xRRGGBB.
typedef struct {
    uint32_t codepoint, fg, bg;
    uint8_t bold, italic, underline, has_bg;
} JetCell;

typedef struct {
    /// A key that isn't plain typing. Return 0 to let GTK have it.
    int (*key)(void *data, unsigned keyval, unsigned state);
    /// Plain typing, after any composing.
    void (*text)(void *data, const char *utf8);
    /// How many cells fit.
    void (*size)(void *data, int cols, int rows);
    /// What the shell printed.
    void (*output)(void *data, const uint8_t *bytes, size_t count);
} JetCallbacks;

GtkWidget *jet_terminal_new(JetCallbacks callbacks, void *data);
void jet_terminal_show(GtkWidget *widget, const JetCell *cells, int cols, int rows,
                       int cursor_x, int cursor_y, int cursor_visible, uint32_t paper, uint32_t cursor);
void jet_terminal_write(GtkWidget *widget, const uint8_t *bytes, size_t count);
