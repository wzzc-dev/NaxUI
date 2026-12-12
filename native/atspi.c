// GTK3/ATK accessibility bridge for the native drawing surface.
//
// Nax publishes a compact semantic tree as JSON. This file parses that tree
// into a GtkAccessible subclass so AT-SPI clients see the same roles, names,
// values, bounds, and actions as the rendered Nax view.

#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <atk/atk.h>
#include <gtk/gtk-a11y.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char *path;
    char *role;
    char *label;
    char *hint;
    char *value;
    gboolean checked;
    gboolean expanded;
    gboolean selected;
    gboolean focused;
    gboolean live_region;
    gboolean range_value;
    gint minimum;
    gint maximum;
    gboolean actionable;
    gboolean enabled;
    gint x;
    gint y;
    gint w;
    gint h;
    GPtrArray *children;
} NaxA11yNode;

typedef struct {
    gint byte_start;
    gint byte_end;
} NaxTextRange;

#define NAX_TEXT_MAX_SELECTIONS 16

typedef struct {
    char *path;
    gint byte_anchor;
    gint byte_caret;
    gboolean active;
    gboolean valid;
    gint selection_count;
    NaxTextRange selections[NAX_TEXT_MAX_SELECTIONS];
} NaxTextSelection;

typedef struct _NaxAccessible NaxAccessible;
typedef struct _NaxAccessibleClass NaxAccessibleClass;
typedef struct _NaxGLArea NaxGLArea;
typedef struct _NaxGLAreaClass NaxGLAreaClass;

struct _NaxAccessible {
    GtkWidgetAccessible parent;
    char *path;
    char *role;
    char *label;
    char *hint;
    char *value;
    gboolean checked;
    gboolean expanded;
    gboolean selected;
    gboolean focused;
    gboolean live_region;
    gboolean range_value;
    gint minimum;
    gint maximum;
    gboolean actionable;
    gboolean enabled;
    gint x;
    gint y;
    gint w;
    gint h;
    GList *children;
    AtkObject *accessible_parent;
};

struct _NaxAccessibleClass {
    GtkWidgetAccessibleClass parent_class;
};

struct _NaxGLArea {
    GtkGLArea parent;
};

struct _NaxGLAreaClass {
    GtkGLAreaClass parent_class;
};

GType nax_accessible_get_type(void);
GType nax_gl_area_get_type(void);

#define NAX_TYPE_ACCESSIBLE (nax_accessible_get_type())
#define NAX_ACCESSIBLE(obj) \
    (G_TYPE_CHECK_INSTANCE_CAST((obj), NAX_TYPE_ACCESSIBLE, NaxAccessible))
#define NAX_IS_ACCESSIBLE(obj) \
    (G_TYPE_CHECK_INSTANCE_TYPE((obj), NAX_TYPE_ACCESSIBLE))

#define NAX_TYPE_GL_AREA (nax_gl_area_get_type())

static void nax_accessible_init(NaxAccessible *self);
static void nax_accessible_class_init(NaxAccessibleClass *klass);
static void nax_accessible_action_init(AtkActionIface *iface);
static void nax_accessible_text_init(AtkTextIface *iface);
static void nax_accessible_value_init(AtkValueIface *iface);
static void nax_accessible_component_init(AtkComponentIface *iface);
static gint nax_accessible_action_count(AtkAction *action);
static NaxAccessible *nax_accessible_find_by_path(NaxAccessible *self,
                                                  const char *path);
static void nax_text_emit_caret_moved(NaxAccessible *self, gint offset);
static void nax_text_emit_selection_changed(NaxAccessible *self);

G_DEFINE_TYPE_WITH_CODE(NaxAccessible, nax_accessible, GTK_TYPE_WIDGET_ACCESSIBLE,
    G_IMPLEMENT_INTERFACE(ATK_TYPE_ACTION, nax_accessible_action_init)
    G_IMPLEMENT_INTERFACE(ATK_TYPE_TEXT, nax_accessible_text_init)
    G_IMPLEMENT_INTERFACE(ATK_TYPE_VALUE, nax_accessible_value_init)
    G_IMPLEMENT_INTERFACE(ATK_TYPE_COMPONENT, nax_accessible_component_init))

static void nax_gl_area_init(NaxGLArea *self);
static void nax_gl_area_class_init(NaxGLAreaClass *klass);

G_DEFINE_TYPE(NaxGLArea, nax_gl_area, GTK_TYPE_GL_AREA)

extern void nax_gtk_a11y_activate(gint x, gint y);
extern void nax_gtk_a11y_set_selection(const char *path, gint byte_anchor,
                                       gint byte_caret);
void nax_gtk_set_a11y_selection(const char *path, int byte_anchor,
                                int byte_caret, int active);

static GtkWidget *g_nax_widget = NULL;
static char *g_nax_pending_json = NULL;
static AtkObject *(*g_nax_default_get_parent)(AtkObject *object) = NULL;
static NaxTextSelection g_nax_selection;
static GHashTable *g_nax_live_regions = NULL;

static char *node_strdup(const char *value) {
    return value ? g_strdup(value) : g_strdup("");
}

static void nax_node_free(gpointer data) {
    NaxA11yNode *node = data;
    if (!node) return;
    g_free(node->path);
    g_free(node->role);
    g_free(node->label);
    g_free(node->hint);
    g_free(node->value);
    if (node->children) g_ptr_array_free(node->children, TRUE);
    g_free(node);
}

static void skip_space(const char **cursor) {
    while (**cursor == ' ' || **cursor == '\n' || **cursor == '\r' ||
           **cursor == '\t') {
        *cursor += 1;
    }
}

static gboolean consume(const char **cursor, char expected) {
    skip_space(cursor);
    if (**cursor != expected) return FALSE;
    *cursor += 1;
    return TRUE;
}

static gboolean parse_string(const char **cursor, char **out) {
    skip_space(cursor);
    if (**cursor != '"') return FALSE;
    *cursor += 1;
    GString *text = g_string_new(NULL);
    while (**cursor && **cursor != '"') {
        unsigned char ch = (unsigned char) **cursor;
        if (ch == '\\') {
            *cursor += 1;
            char escaped = **cursor;
            if (!escaped) {
                g_string_free(text, TRUE);
                return FALSE;
            }
            switch (escaped) {
                case '"': g_string_append_c(text, '"'); break;
                case '\\': g_string_append_c(text, '\\'); break;
                case 'n': g_string_append_c(text, '\n'); break;
                case 'r': g_string_append_c(text, '\r'); break;
                case 't': g_string_append_c(text, '\t'); break;
                default:
                    g_string_append_c(text, escaped);
                    break;
            }
            *cursor += 1;
            continue;
        }
        g_string_append_c(text, (char) ch);
        *cursor += 1;
    }
    if (!consume(cursor, '"')) {
        g_string_free(text, TRUE);
        return FALSE;
    }
    *out = g_string_free(text, FALSE);
    return TRUE;
}

static gboolean skip_value(const char **cursor);

static gboolean skip_array(const char **cursor) {
    if (!consume(cursor, '[')) return FALSE;
    skip_space(cursor);
    if (consume(cursor, ']')) return TRUE;
    for (;;) {
        if (!skip_value(cursor)) return FALSE;
        skip_space(cursor);
        if (consume(cursor, ']')) return TRUE;
        if (!consume(cursor, ',')) return FALSE;
    }
}

static gboolean skip_object(const char **cursor) {
    if (!consume(cursor, '{')) return FALSE;
    skip_space(cursor);
    if (consume(cursor, '}')) return TRUE;
    for (;;) {
        char *key = NULL;
        if (!parse_string(cursor, &key)) return FALSE;
        g_free(key);
        if (!consume(cursor, ':')) return FALSE;
        if (!skip_value(cursor)) return FALSE;
        skip_space(cursor);
        if (consume(cursor, '}')) return TRUE;
        if (!consume(cursor, ',')) return FALSE;
    }
}

static gboolean skip_value(const char **cursor) {
    skip_space(cursor);
    if (**cursor == '"') {
        char *ignored = NULL;
        gboolean ok = parse_string(cursor, &ignored);
        g_free(ignored);
        return ok;
    }
    if (**cursor == '{') return skip_object(cursor);
    if (**cursor == '[') return skip_array(cursor);
    const char *start = *cursor;
    while (**cursor && **cursor != ',' && **cursor != '}' && **cursor != ']') {
        *cursor += 1;
    }
    return *cursor != start;
}

static gboolean parse_bool(const char **cursor, gboolean *out) {
    skip_space(cursor);
    if (g_str_has_prefix(*cursor, "true")) {
        *cursor += 4;
        *out = TRUE;
        return TRUE;
    }
    if (g_str_has_prefix(*cursor, "false")) {
        *cursor += 5;
        *out = FALSE;
        return TRUE;
    }
    return FALSE;
}

static gboolean parse_int(const char **cursor, gint *out) {
    skip_space(cursor);
    char *end = NULL;
    long value = strtol(*cursor, &end, 10);
    if (end == *cursor) return FALSE;
    *out = (gint) value;
    *cursor = end;
    return TRUE;
}

static NaxA11yNode *parse_node(const char **cursor);

static gboolean parse_children(const char **cursor, GPtrArray *children) {
    if (!consume(cursor, '[')) return FALSE;
    skip_space(cursor);
    if (consume(cursor, ']')) return TRUE;
    for (;;) {
        NaxA11yNode *child = parse_node(cursor);
        if (!child) return FALSE;
        g_ptr_array_add(children, child);
        skip_space(cursor);
        if (consume(cursor, ']')) return TRUE;
        if (!consume(cursor, ',')) return FALSE;
    }
}

static NaxA11yNode *parse_node(const char **cursor) {
    if (!consume(cursor, '{')) return NULL;
    NaxA11yNode *node = g_new0(NaxA11yNode, 1);
    node->path = g_strdup("");
    node->role = g_strdup("unknown");
    node->label = g_strdup("");
    node->hint = g_strdup("");
    node->value = g_strdup("");
    node->enabled = TRUE;
    node->children = g_ptr_array_new_with_free_func(nax_node_free);
    skip_space(cursor);
    if (consume(cursor, '}')) return node;
    for (;;) {
        char *key = NULL;
        if (!parse_string(cursor, &key) || !consume(cursor, ':')) {
            g_free(key);
            nax_node_free(node);
            return NULL;
        }
        gboolean ok = TRUE;
        if (g_strcmp0(key, "path") == 0) {
            g_free(node->path);
            ok = parse_string(cursor, &node->path);
        } else if (g_strcmp0(key, "role") == 0) {
            g_free(node->role);
            ok = parse_string(cursor, &node->role);
        } else if (g_strcmp0(key, "label") == 0) {
            g_free(node->label);
            ok = parse_string(cursor, &node->label);
        } else if (g_strcmp0(key, "hint") == 0) {
            g_free(node->hint);
            ok = parse_string(cursor, &node->hint);
        } else if (g_strcmp0(key, "value") == 0) {
            g_free(node->value);
            ok = parse_string(cursor, &node->value);
        } else if (g_strcmp0(key, "checked") == 0) {
            ok = parse_bool(cursor, &node->checked);
        } else if (g_strcmp0(key, "expanded") == 0) {
            ok = parse_bool(cursor, &node->expanded);
        } else if (g_strcmp0(key, "selected") == 0) {
            ok = parse_bool(cursor, &node->selected);
        } else if (g_strcmp0(key, "focused") == 0) {
            ok = parse_bool(cursor, &node->focused);
        } else if (g_strcmp0(key, "liveRegion") == 0) {
            ok = parse_bool(cursor, &node->live_region);
        } else if (g_strcmp0(key, "rangeValue") == 0) {
            ok = parse_bool(cursor, &node->range_value);
        } else if (g_strcmp0(key, "min") == 0) {
            ok = parse_int(cursor, &node->minimum);
        } else if (g_strcmp0(key, "max") == 0) {
            ok = parse_int(cursor, &node->maximum);
        } else if (g_strcmp0(key, "actionable") == 0) {
            ok = parse_bool(cursor, &node->actionable);
        } else if (g_strcmp0(key, "enabled") == 0) {
            ok = parse_bool(cursor, &node->enabled);
        } else if (g_strcmp0(key, "x") == 0) {
            ok = parse_int(cursor, &node->x);
        } else if (g_strcmp0(key, "y") == 0) {
            ok = parse_int(cursor, &node->y);
        } else if (g_strcmp0(key, "w") == 0) {
            ok = parse_int(cursor, &node->w);
        } else if (g_strcmp0(key, "h") == 0) {
            ok = parse_int(cursor, &node->h);
        } else if (g_strcmp0(key, "children") == 0) {
            ok = parse_children(cursor, node->children);
        } else {
            ok = skip_value(cursor);
        }
        g_free(key);
        if (!ok) {
            nax_node_free(node);
            return NULL;
        }
        skip_space(cursor);
        if (consume(cursor, '}')) return node;
        if (!consume(cursor, ',')) {
            nax_node_free(node);
            return NULL;
        }
    }
}

static AtkRole role_for_name(const char *role) {
    if (g_strcmp0(role, "group") == 0) return ATK_ROLE_PANEL;
    if (g_strcmp0(role, "grid") == 0) return ATK_ROLE_TABLE;
    if (g_strcmp0(role, "text") == 0) return ATK_ROLE_STATIC;
    if (g_strcmp0(role, "status") == 0) return ATK_ROLE_STATUSBAR;
    if (g_strcmp0(role, "textbox") == 0) return ATK_ROLE_ENTRY;
    if (g_strcmp0(role, "button") == 0) return ATK_ROLE_PUSH_BUTTON;
    if (g_strcmp0(role, "checkbox") == 0) return ATK_ROLE_CHECK_BOX;
    if (g_strcmp0(role, "radio") == 0) return ATK_ROLE_RADIO_BUTTON;
    if (g_strcmp0(role, "radiogroup") == 0) return ATK_ROLE_PANEL;
    if (g_strcmp0(role, "switch") == 0) return ATK_ROLE_TOGGLE_BUTTON;
    if (g_strcmp0(role, "slider") == 0) return ATK_ROLE_SLIDER;
    if (g_strcmp0(role, "combobox") == 0) return ATK_ROLE_COMBO_BOX;
    if (g_strcmp0(role, "tree") == 0) return ATK_ROLE_TREE;
    if (g_strcmp0(role, "treeitem") == 0) return ATK_ROLE_TREE_ITEM;
    if (g_strcmp0(role, "progressbar") == 0) return ATK_ROLE_PROGRESS_BAR;
    if (g_strcmp0(role, "separator") == 0) return ATK_ROLE_SEPARATOR;
    if (g_strcmp0(role, "presentation") == 0) return ATK_ROLE_FILLER;
    if (g_strcmp0(role, "heading") == 0) return ATK_ROLE_HEADING;
    if (g_strcmp0(role, "dialog") == 0) return ATK_ROLE_DIALOG;
    if (g_strcmp0(role, "alert") == 0) return ATK_ROLE_ALERT;
    if (g_strcmp0(role, "tablist") == 0) return ATK_ROLE_PAGE_TAB_LIST;
    if (g_strcmp0(role, "tab") == 0) return ATK_ROLE_PAGE_TAB;
    if (g_strcmp0(role, "table") == 0) return ATK_ROLE_TABLE;
    if (g_strcmp0(role, "row") == 0) return ATK_ROLE_TABLE_ROW;
    if (g_strcmp0(role, "cell") == 0) return ATK_ROLE_TABLE_CELL;
    if (g_strcmp0(role, "list") == 0) return ATK_ROLE_LIST;
    if (g_strcmp0(role, "listitem") == 0) return ATK_ROLE_LIST_ITEM;
    if (g_strcmp0(role, "img") == 0) return ATK_ROLE_IMAGE;
    if (g_strcmp0(role, "navigation") == 0) return ATK_ROLE_LANDMARK;
    if (g_strcmp0(role, "link") == 0) return ATK_ROLE_LINK;
    if (g_strcmp0(role, "spinbutton") == 0) return ATK_ROLE_SPIN_BUTTON;
    if (g_strcmp0(role, "menu") == 0) return ATK_ROLE_MENU;
    if (g_strcmp0(role, "menuitem") == 0) return ATK_ROLE_MENU_ITEM;
    if (g_strcmp0(role, "tooltip") == 0) return ATK_ROLE_TOOL_TIP;
    return ATK_ROLE_UNKNOWN;
}

static AtkRole role_for_node(const char *role, gboolean live_region) {
    if (g_strcmp0(role, "status") == 0) {
        return live_region ? ATK_ROLE_NOTIFICATION : ATK_ROLE_STATUSBAR;
    }
    return role_for_name(role);
}

static AtkObject *nax_accessible_child_by_path(NaxAccessible *self,
                                               const char *path) {
    for (GList *item = self->children; item; item = item->next) {
        NaxAccessible *child = NAX_ACCESSIBLE(item->data);
        if (g_strcmp0(child->path, path) == 0) return ATK_OBJECT(child);
    }
    return NULL;
}

static AtkObject *nax_accessible_get_parent(AtkObject *object) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    if (self->accessible_parent) return self->accessible_parent;
    return g_nax_default_get_parent ? g_nax_default_get_parent(object) : NULL;
}

static void nax_accessible_set_parent(AtkObject *object, AtkObject *parent) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    self->accessible_parent = parent;
    atk_object_set_parent(object, parent);
}

static void nax_accessible_notify_text(NaxAccessible *self,
                                       const char *property) {
    AtkPropertyValues values;
    memset(&values, 0, sizeof(values));
    values.property_name = property;
    if (g_strcmp0(property, "accessible-role") == 0) {
        g_value_init(&values.old_value, G_TYPE_INT);
        g_value_init(&values.new_value, G_TYPE_INT);
        g_value_set_int(&values.old_value, atk_object_get_role(ATK_OBJECT(self)));
        g_value_set_int(&values.new_value, atk_object_get_role(ATK_OBJECT(self)));
    } else {
        g_value_init(&values.old_value, G_TYPE_STRING);
        g_value_init(&values.new_value, G_TYPE_STRING);
        g_value_set_string(&values.old_value, "");
        const char *text = self->value && self->value[0] ? self->value
                                                         : (self->label ? self->label : "");
        g_value_set_string(&values.new_value, text);
    }
    char *detail = g_strdup_printf("property-change::%s", property);
    g_signal_emit_by_name(ATK_OBJECT(self), detail, &values);
    g_free(detail);
    g_value_unset(&values.old_value);
    g_value_unset(&values.new_value);
}

// Screen readers do not reliably announce a combo box's new text value from
// the generic accessible-value property event: Orca inspects the numeric
// AtkValue, which is 0.0 for string-valued combo boxes, and ignores the
// change. Emit the standard ATK notification for discrete combo box value
// changes so the selected label (and multi-select count) is spoken once.
static void nax_accessible_announce_value(NaxAccessible *self,
                                           const char *previous,
                                           const char *next) {
    if (!next || !next[0]) return;
    if (g_strcmp0(self->role, "combobox") != 0) return;
    if (!previous || !previous[0] || g_strcmp0(previous, next) == 0) return;
    g_signal_emit_by_name(ATK_OBJECT(self), "notification", next,
                          ATK_LIVE_POLITE);
}

static void nax_accessible_apply(NaxAccessible *self, const NaxA11yNode *src) {
    gboolean name_changed = g_strcmp0(self->label, src->label) != 0 ||
                            g_strcmp0(self->hint, src->hint) != 0;
    gboolean text_changed = g_strcmp0(self->value, src->value) != 0 ||
                            g_strcmp0(self->label, src->label) != 0;
    gboolean value_changed = g_strcmp0(self->value, src->value) != 0;
    gchar *previous_value = g_strdup(self->value ? self->value : "");
    AtkRole new_role = role_for_node(src->role, src->live_region);
    AtkRole previous_role = role_for_node(self->role, self->live_region);
    gboolean role_changed = new_role != previous_role;
    gboolean live_changed = self->live_region != src->live_region;
    gboolean checked_changed = self->checked != src->checked;
    gboolean selected_changed = self->selected != src->selected;
    gboolean expanded_changed = self->expanded != src->expanded;
    gboolean enabled_changed = self->enabled != src->enabled;
    gboolean focus_changed = self->focused != src->focused;

    g_free(self->path);
    g_free(self->role);
    g_free(self->label);
    g_free(self->hint);
    g_free(self->value);
    self->path = node_strdup(src->path);
    self->role = node_strdup(src->role);
    self->label = node_strdup(src->label);
    self->hint = node_strdup(src->hint);
    self->value = node_strdup(src->value);
    self->checked = src->checked;
    self->expanded = src->expanded;
    self->selected = src->selected;
    self->focused = src->focused;
    self->live_region = src->live_region;
    self->range_value = src->range_value;
    self->minimum = src->minimum;
    self->maximum = src->maximum;
    self->actionable = src->actionable;
    self->enabled = src->enabled;
    self->x = src->x;
    self->y = src->y;
    self->w = src->w;
    self->h = src->h;

    AtkObject *object = ATK_OBJECT(self);
    if (name_changed) {
        atk_object_set_name(object, self->label);
        atk_object_set_description(object, self->hint);
        nax_accessible_notify_text(self, "accessible-name");
    }
    if (text_changed) nax_accessible_notify_text(self, "accessible-value");
    if (value_changed) {
        nax_accessible_announce_value(self, previous_value, self->value);
    }
    g_free(previous_value);
    if (role_changed) {
        atk_object_set_role(object, new_role);
        nax_accessible_notify_text(self, "accessible-role");
    }
    if (live_changed) {
        const char *live = g_strcmp0(self->role, "alert") == 0
            ? "assertive" : "polite";
        g_signal_emit_by_name(object, "attribute-changed", "container-live", live);
    }
    if (checked_changed) {
        atk_object_notify_state_change(object, ATK_STATE_CHECKED, self->checked);
    }
    if (selected_changed) {
        atk_object_notify_state_change(object, ATK_STATE_SELECTED, self->selected);
    }
    if (expanded_changed) {
        atk_object_notify_state_change(object, ATK_STATE_EXPANDED, self->expanded);
    }
    if (enabled_changed) {
        atk_object_notify_state_change(object, ATK_STATE_ENABLED, self->enabled);
    }
    if (focus_changed && self->focused) {
        g_signal_emit_by_name(object, "state-change", "focused", TRUE);
    }

    GList *kept = NULL;
    GHashTable *seen = g_hash_table_new(g_direct_hash, g_direct_equal);
    for (guint index = 0; index < src->children->len; ++index) {
        NaxA11yNode *child_node = g_ptr_array_index(src->children, index);
        AtkObject *child_object = nax_accessible_child_by_path(self, child_node->path);
        NaxAccessible *child = NULL;
        if (child_object) {
            child = NAX_ACCESSIBLE(child_object);
        } else {
            child = NAX_ACCESSIBLE(g_object_new(NAX_TYPE_ACCESSIBLE, NULL));
            nax_accessible_set_parent(ATK_OBJECT(child), object);
        }
        nax_accessible_apply(child, child_node);
        g_hash_table_add(seen, child);
        kept = g_list_append(kept, child);
        if (!child_object) {
            g_signal_emit_by_name(object, "children-changed::add",
                                  index, ATK_OBJECT(child));
        }
    }
    guint index = src->children->len;
    for (GList *item = self->children; item; item = item->next) {
        if (g_hash_table_contains(seen, item->data)) continue;
        AtkObject *removed = ATK_OBJECT(item->data);
        g_signal_emit_by_name(object, "children-changed::remove", index, removed);
        nax_accessible_set_parent(removed, NULL);
        g_object_unref(removed);
        index += 1;
    }
    g_list_free(self->children);
    g_hash_table_destroy(seen);
    self->children = kept;
}

static void nax_accessible_init(NaxAccessible *self) {
    self->path = g_strdup("");
    self->role = g_strdup("group");
    self->label = g_strdup("");
    self->hint = g_strdup("");
    self->value = g_strdup("");
    self->enabled = TRUE;
    self->live_region = FALSE;
    self->children = NULL;
    self->accessible_parent = NULL;
    atk_object_set_role(ATK_OBJECT(self), ATK_ROLE_PANEL);
}

static void nax_accessible_finalize(GObject *object) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    g_free(self->path);
    g_free(self->role);
    g_free(self->label);
    g_free(self->hint);
    g_free(self->value);
    for (GList *item = self->children; item; item = item->next) {
        nax_accessible_set_parent(ATK_OBJECT(item->data), NULL);
        g_object_unref(item->data);
    }
    g_list_free(self->children);
    self->children = NULL;
    G_OBJECT_CLASS(nax_accessible_parent_class)->finalize(object);
}

static void nax_accessible_initialize(AtkObject *object, gpointer data) {
    if (ATK_OBJECT_CLASS(nax_accessible_parent_class)->initialize) {
        ATK_OBJECT_CLASS(nax_accessible_parent_class)->initialize(object, data);
    }
    atk_object_set_role(object, ATK_ROLE_PANEL);
}

static gint nax_accessible_get_n_children(AtkObject *object) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    return (gint) g_list_length(self->children);
}

static AtkObject *nax_accessible_ref_child(AtkObject *object, gint index) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    AtkObject *child = g_list_nth_data(self->children, (guint) index);
    if (!child) return NULL;
    g_object_ref(child);
    return child;
}

static gint nax_accessible_get_index_in_parent(AtkObject *object) {
    AtkObject *parent = atk_object_get_parent(object);
    if (!parent || !NAX_IS_ACCESSIBLE(parent)) return -1;
    NaxAccessible *self = NAX_ACCESSIBLE(parent);
    gint index = 0;
    for (GList *item = self->children; item; item = item->next, index += 1) {
        if (item->data == object) return index;
    }
    return -1;
}

static AtkStateSet *nax_accessible_ref_state_set(AtkObject *object) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    AtkStateSet *states = atk_state_set_new();
    atk_state_set_add_state(states, ATK_STATE_VISIBLE);
    atk_state_set_add_state(states, ATK_STATE_SHOWING);
    if (self->enabled) {
        atk_state_set_add_state(states, ATK_STATE_ENABLED);
        atk_state_set_add_state(states, ATK_STATE_SENSITIVE);
    }
    if (self->actionable) {
        atk_state_set_add_state(states, ATK_STATE_FOCUSABLE);
    }
    if (self->focused) {
        atk_state_set_add_state(states, ATK_STATE_FOCUSED);
    }
    if (g_strcmp0(self->role, "textbox") == 0) {
        atk_state_set_add_state(states, ATK_STATE_EDITABLE);
        atk_state_set_add_state(states, ATK_STATE_SINGLE_LINE);
    }
    if (g_strcmp0(self->role, "checkbox") == 0) {
        atk_state_set_add_state(states, ATK_STATE_CHECKABLE);
        if (self->checked) atk_state_set_add_state(states, ATK_STATE_CHECKED);
    }
    if (g_strcmp0(self->role, "radio") == 0 ||
        g_strcmp0(self->role, "switch") == 0) {
        atk_state_set_add_state(states, ATK_STATE_CHECKABLE);
        if (self->checked) atk_state_set_add_state(states, ATK_STATE_CHECKED);
    }
    if (g_strcmp0(self->role, "treeitem") == 0) {
        atk_state_set_add_state(states, ATK_STATE_SELECTABLE);
        if (self->selected) atk_state_set_add_state(states, ATK_STATE_SELECTED);
        if (self->expanded) atk_state_set_add_state(states, ATK_STATE_EXPANDED);
        else atk_state_set_add_state(states, ATK_STATE_COLLAPSED);
    }
    return states;
}

static AtkAttributeSet *nax_accessible_get_attributes(AtkObject *object) {
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    if (!self->live_region) return NULL;
    AtkAttributeSet *attributes = NULL;
    AtkAttribute *live = g_new0(AtkAttribute, 1);
    live->name = g_strdup("container-live");
    live->value = g_strdup(g_strcmp0(self->role, "alert") == 0
        ? "assertive" : "polite");
    attributes = g_slist_prepend(attributes, live);
    return attributes;
}

static const char *nax_accessible_live_text(NaxAccessible *self) {
    if (self->label && self->label[0]) return self->label;
    if (self->value && self->value[0]) return self->value;
    return "";
}

static void nax_accessible_collect_live(AtkObject *object, GHashTable *live) {
    if (!NAX_IS_ACCESSIBLE(object)) return;
    NaxAccessible *self = NAX_ACCESSIBLE(object);
    if (self->live_region && self->path && self->path[0]) {
        g_hash_table_insert(live, g_strdup(self->path),
                            g_strdup(nax_accessible_live_text(self)));
    }
    for (GList *item = self->children; item; item = item->next) {
        nax_accessible_collect_live(ATK_OBJECT(item->data), live);
    }
}

static void nax_accessible_announce_new_live(AtkObject *root) {
    GHashTable *current = g_hash_table_new_full(g_str_hash, g_str_equal,
                                                g_free, g_free);
    nax_accessible_collect_live(root, current);
    if (!g_nax_live_regions) {
        g_nax_live_regions = g_hash_table_new_full(g_str_hash, g_str_equal,
                                                   g_free, g_free);
    }
    GHashTableIter iter;
    gpointer path;
    gpointer text;
    g_hash_table_iter_init(&iter, current);
    while (g_hash_table_iter_next(&iter, &path, &text)) {
        const char *previous = g_hash_table_lookup(g_nax_live_regions, path);
        if (previous && g_strcmp0(previous, text) == 0) continue;
        const char *announcement = text;
        if (!announcement || !announcement[0]) continue;
        NaxAccessible *self = nax_accessible_find_by_path(
            NAX_ACCESSIBLE(root), path);
        if (!self) continue;
        gint politeness = g_strcmp0(self->role, "alert") == 0
            ? ATK_LIVE_ASSERTIVE : ATK_LIVE_POLITE;
        fprintf(stderr, "native: notification path=%s text=%s\n",
                self->path, announcement);
        g_signal_emit_by_name(ATK_OBJECT(self), "notification",
                              announcement, politeness);
    }
    g_hash_table_destroy(g_nax_live_regions);
    g_nax_live_regions = current;
}

static void nax_accessible_class_init(NaxAccessibleClass *klass) {
    GObjectClass *object_class = G_OBJECT_CLASS(klass);
    AtkObjectClass *atk_class = ATK_OBJECT_CLASS(klass);
    object_class->finalize = nax_accessible_finalize;
    atk_class->initialize = nax_accessible_initialize;
    atk_class->get_n_children = nax_accessible_get_n_children;
    atk_class->ref_child = nax_accessible_ref_child;
    atk_class->get_index_in_parent = nax_accessible_get_index_in_parent;
    atk_class->ref_state_set = nax_accessible_ref_state_set;
    atk_class->get_attributes = nax_accessible_get_attributes;
    g_nax_default_get_parent = atk_class->get_parent;
    atk_class->get_parent = nax_accessible_get_parent;
}

static const char *nax_accessible_text(NaxAccessible *self) {
    if (self->value && self->value[0]) return self->value;
    return self->label ? self->label : "";
}

// Nax caret offsets are UTF-8 byte offsets. ATK/AT-SPI addresses text in
// Unicode character offsets, so every getter must translate across the
// boundary. Offsets inside a multi-byte sequence round down to the preceding
// character boundary, and out-of-range values are clamped to the text.
static gint nax_text_byte_to_character_offset(const char *value, gint byte_offset) {
    if (!value || byte_offset <= 0) return 0;
    gsize length = strlen(value);
    gsize offset = (gsize) byte_offset;
    if (offset >= length) return (gint) g_utf8_strlen(value, -1);
    while (offset > 0 && (value[offset] & 0xc0) == 0x80) {
        offset -= 1;
    }
    return (gint) g_utf8_pointer_to_offset(value, value + offset);
}

static gint nax_text_character_count(const char *value) {
    return (gint) g_utf8_strlen(value ? value : "", -1);
}

static gint nax_text_character_to_byte_offset(const char *value,
                                              gint character_offset) {
    if (!value || character_offset <= 0) return 0;
    gint count = nax_text_character_count(value);
    if (character_offset > count) character_offset = count;
    const char *at = g_utf8_offset_to_pointer(value, character_offset);
    return (gint) (at - value);
}

// ATK writes character offsets, but Nax stores byte offsets. Clamp to the
// value length and snap an invalid byte offset down to a UTF-8 boundary so a
// selection can never split a multi-byte sequence.
static gint nax_text_clamp_byte_offset(const char *value, gint byte_offset) {
    if (!value) value = "";
    gint length = (gint) strlen(value);
    if (byte_offset < 0) byte_offset = 0;
    if (byte_offset > length) byte_offset = length;
    while (byte_offset > 0 &&
           (((unsigned char) value[byte_offset]) & 0xc0) == 0x80) {
        byte_offset -= 1;
    }
    return byte_offset;
}

static void nax_text_ranges_clear(void) {
    g_nax_selection.selection_count = 0;
}

static void nax_text_ranges_remove_at(gint index) {
    if (index < 0 || index >= g_nax_selection.selection_count) return;
    for (gint i = index; i + 1 < g_nax_selection.selection_count; ++i) {
        g_nax_selection.selections[i] = g_nax_selection.selections[i + 1];
    }
    g_nax_selection.selection_count -= 1;
}

// Add a byte range, merging any overlap into one range. Adjacent but
// non-overlapping ranges stay separate, matching the way multi-selection
// clients can select two neighbouring words. Returns FALSE when the fixed
// capacity is exhausted without a merge.
static gboolean nax_text_ranges_add_or_merge(gint start, gint end) {
    if (start >= end) return FALSE;
    gint i = 0;
    while (i < g_nax_selection.selection_count) {
        NaxTextRange range = g_nax_selection.selections[i];
        if (!(end <= range.byte_start || start >= range.byte_end)) {
            if (range.byte_start < start) start = range.byte_start;
            if (range.byte_end > end) end = range.byte_end;
            nax_text_ranges_remove_at(i);
            i = 0;
            continue;
        }
        i += 1;
    }
    if (g_nax_selection.selection_count >= NAX_TEXT_MAX_SELECTIONS) {
        return FALSE;
    }
    g_nax_selection.selections[g_nax_selection.selection_count].byte_start =
        start;
    g_nax_selection.selections[g_nax_selection.selection_count].byte_end = end;
    g_nax_selection.selection_count += 1;
    return TRUE;
}

static gboolean nax_text_ranges_match(gint start, gint end) {
    for (gint i = 0; i < g_nax_selection.selection_count; ++i) {
        if (g_nax_selection.selections[i].byte_start == start &&
            g_nax_selection.selections[i].byte_end == end) {
            return TRUE;
        }
    }
    return FALSE;
}

static void nax_text_ranges_reset_single(gint byte_anchor, gint byte_caret,
                                         const char *value) {
    nax_text_ranges_clear();
    if (byte_caret < 0 || byte_anchor == byte_caret) return;
    gint start = nax_text_clamp_byte_offset(value, byte_anchor);
    gint end = nax_text_clamp_byte_offset(value, byte_caret);
    if (start > end) {
        gint swap = start;
        start = end;
        end = swap;
    }
    (void) nax_text_ranges_add_or_merge(start, end);
}

static gboolean nax_text_selection_target(NaxAccessible *self) {
    return g_nax_selection.valid && g_nax_selection.active &&
           g_strcmp0(g_nax_selection.path, self->path) == 0;
}

static NaxAccessible *nax_accessible_find_by_path(NaxAccessible *self,
                                                  const char *path) {
    if (!self || !path) return NULL;
    if (g_strcmp0(self->path, path) == 0) return self;
    for (GList *item = self->children; item; item = item->next) {
        NaxAccessible *found = nax_accessible_find_by_path(
            NAX_ACCESSIBLE(item->data), path);
        if (found) return found;
    }
    return NULL;
}

static gboolean nax_text_selection_range(NaxAccessible *self, gint index,
                                         gint *start, gint *end) {
    if (!nax_text_selection_target(self) || index < 0 ||
        index >= g_nax_selection.selection_count) {
        if (start) *start = 0;
        if (end) *end = 0;
        return FALSE;
    }
    const char *value = nax_accessible_text(self);
    NaxTextRange range = g_nax_selection.selections[index];
    gint range_start = nax_text_byte_to_character_offset(value,
                                                         range.byte_start);
    gint range_end = nax_text_byte_to_character_offset(value, range.byte_end);
    if (range_start > range_end) {
        gint swap = range_start;
        range_start = range_end;
        range_end = swap;
    }
    if (start) *start = range_start;
    if (end) *end = range_end;
    return range_start != range_end;
}

static const gchar *nax_accessible_action_get_name(AtkAction *action, gint index) {
    (void) action;
    return index == 0 ? "click" : NULL;
}

static const gchar *nax_accessible_action_get_description(AtkAction *action,
                                                          gint index) {
    (void) action;
    return index == 0 ? "Activate the NaxUI control" : NULL;
}

static gboolean nax_accessible_action_do_action(AtkAction *action, gint index) {
    NaxAccessible *self = NAX_ACCESSIBLE(action);
    if (index != 0 || !self->actionable || !self->enabled) return FALSE;
    gint x = self->x + (self->w > 0 ? self->w / 2 : 0);
    gint y = self->y + (self->h > 0 ? self->h / 2 : 0);
    nax_gtk_a11y_activate(x, y);
    return TRUE;
}

static void nax_accessible_action_init(AtkActionIface *iface) {
    iface->do_action = nax_accessible_action_do_action;
    iface->get_n_actions = nax_accessible_action_count;
    iface->get_name = nax_accessible_action_get_name;
    iface->get_description = nax_accessible_action_get_description;
}

static gint nax_accessible_action_count(AtkAction *action) {
    NaxAccessible *self = NAX_ACCESSIBLE(action);
    return self->actionable && self->enabled ? 1 : 0;
}

static gchar *nax_accessible_get_text(AtkText *text, gint start, gint end) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    const char *value = nax_accessible_text(self);
    glong count = g_utf8_strlen(value, -1);
    if (start < 0) start = 0;
    if (end < 0 || end > count) end = count;
    if (start > count) start = count;
    if (end < start) end = start;
    const char *begin = g_utf8_offset_to_pointer(value, start);
    const char *finish = g_utf8_offset_to_pointer(value, end);
    return g_strndup(begin, (gsize) (finish - begin));
}

static gunichar nax_accessible_get_character_at_offset(AtkText *text,
                                                       gint offset) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    const char *value = nax_accessible_text(self);
    glong count = g_utf8_strlen(value, -1);
    if (offset < 0 || offset >= count) return 0;
    return g_utf8_get_char(g_utf8_offset_to_pointer(value, offset));
}

static gint nax_accessible_get_character_count(AtkText *text) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    return (gint) g_utf8_strlen(nax_accessible_text(self), -1);
}

static gint nax_accessible_text_get_caret_offset(AtkText *text) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    const char *value = nax_accessible_text(self);
    if (nax_text_selection_target(self) && g_nax_selection.byte_caret >= 0) {
        return nax_text_byte_to_character_offset(
            value, g_nax_selection.byte_caret);
    }
    return nax_text_character_count(value);
}

static gboolean nax_text_prepare_target(NaxAccessible *self) {
    if (!self->path || !self->path[0]) return FALSE;
    if (g_strcmp0(g_nax_selection.path, self->path) != 0) {
        g_free(g_nax_selection.path);
        g_nax_selection.path = g_strdup(self->path);
        nax_text_ranges_clear();
    }
    g_nax_selection.active = TRUE;
    g_nax_selection.valid = TRUE;
    return TRUE;
}

static gboolean nax_accessible_text_set_caret_offset(AtkText *text, gint offset) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    if (!nax_text_prepare_target(self)) return FALSE;
    const char *value = nax_accessible_text(self);
    gint count = nax_text_character_count(value);
    if (offset < 0) offset = 0;
    if (offset > count) offset = count;
    gint byte_offset = nax_text_character_to_byte_offset(value, offset);
    nax_text_ranges_clear();
    g_nax_selection.byte_anchor = byte_offset;
    g_nax_selection.byte_caret = byte_offset;
    nax_gtk_a11y_set_selection(self->path, byte_offset, byte_offset);
    nax_text_emit_caret_moved(self, offset);
    nax_text_emit_selection_changed(self);
    return TRUE;
}

static gboolean nax_accessible_text_set_selection(AtkText *text,
                                                  gint selection_num,
                                                  gint start_offset,
                                                  gint end_offset) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    if (!nax_text_prepare_target(self) || selection_num < 0) return FALSE;
    const char *value = nax_accessible_text(self);
    gint count = nax_text_character_count(value);
    if (start_offset < 0) start_offset = 0;
    if (end_offset < 0) end_offset = 0;
    if (start_offset > count) start_offset = count;
    if (end_offset > count) end_offset = count;
    gint byte_start = nax_text_character_to_byte_offset(value, start_offset);
    gint byte_end = nax_text_character_to_byte_offset(value, end_offset);
    gint range_start = byte_start < byte_end ? byte_start : byte_end;
    gint range_end = byte_start < byte_end ? byte_end : byte_start;

    if (g_nax_selection.selection_count == 0) {
        if (selection_num != 0) return FALSE;
    } else if (selection_num >= g_nax_selection.selection_count) {
        return FALSE;
    } else {
        nax_text_ranges_remove_at(selection_num);
    }
    if (range_start != range_end) {
        if (!nax_text_ranges_add_or_merge(range_start, range_end)) {
            return FALSE;
        }
    }
    g_nax_selection.byte_anchor = byte_start;
    g_nax_selection.byte_caret = byte_end;
    nax_gtk_a11y_set_selection(self->path, byte_start, byte_end);
    nax_text_emit_caret_moved(
        self, nax_text_byte_to_character_offset(value, byte_end));
    nax_text_emit_selection_changed(self);
    return TRUE;
}

static gboolean nax_accessible_text_add_selection(AtkText *text,
                                                 gint start_offset,
                                                 gint end_offset) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    if (!nax_text_prepare_target(self)) return FALSE;
    const char *value = nax_accessible_text(self);
    gint count = nax_text_character_count(value);
    if (start_offset < 0) start_offset = 0;
    if (end_offset < 0) end_offset = 0;
    if (start_offset > count) start_offset = count;
    if (end_offset > count) end_offset = count;
    gint byte_start = nax_text_character_to_byte_offset(value, start_offset);
    gint byte_end = nax_text_character_to_byte_offset(value, end_offset);
    gint range_start = byte_start < byte_end ? byte_start : byte_end;
    gint range_end = byte_start < byte_end ? byte_end : byte_start;
    if (range_start == range_end ||
        !nax_text_ranges_add_or_merge(range_start, range_end)) {
        return FALSE;
    }
    g_nax_selection.byte_anchor = byte_start;
    g_nax_selection.byte_caret = byte_end;
    nax_gtk_a11y_set_selection(self->path, byte_start, byte_end);
    nax_text_emit_caret_moved(
        self, nax_text_byte_to_character_offset(value, byte_end));
    nax_text_emit_selection_changed(self);
    return TRUE;
}

static gboolean nax_accessible_text_remove_selection(AtkText *text,
                                                     gint selection_num) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    if (!nax_text_selection_target(self) || selection_num < 0 ||
        selection_num >= g_nax_selection.selection_count) {
        return FALSE;
    }
    const char *value = nax_accessible_text(self);
    gint old_caret = g_nax_selection.byte_caret >= 0
        ? nax_text_byte_to_character_offset(value, g_nax_selection.byte_caret)
        : nax_text_character_count(value);
    nax_text_ranges_remove_at(selection_num);
    if (g_nax_selection.selection_count == 0) {
        gint end_byte = (gint) strlen(value);
        g_nax_selection.byte_anchor = end_byte;
        g_nax_selection.byte_caret = end_byte;
        nax_gtk_a11y_set_selection(self->path, end_byte, end_byte);
    } else {
        NaxTextRange first = g_nax_selection.selections[0];
        nax_gtk_a11y_set_selection(self->path, first.byte_start, first.byte_end);
    }
    if (g_nax_selection.byte_caret >= 0) {
        gint caret = nax_text_byte_to_character_offset(
            value, g_nax_selection.byte_caret);
        if (caret != old_caret) nax_text_emit_caret_moved(self, caret);
    }
    nax_text_emit_selection_changed(self);
    return TRUE;
}

static gint nax_accessible_text_get_n_selections(AtkText *text) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    if (!nax_text_selection_target(self)) return 0;
    return g_nax_selection.selection_count;
}

static gchar *nax_accessible_text_get_selection(AtkText *text,
                                                gint selection_num,
                                                gint *start,
                                                gint *end) {
    NaxAccessible *self = NAX_ACCESSIBLE(text);
    gint selected_start = 0;
    gint selected_end = 0;
    if (!nax_text_selection_range(self, selection_num, &selected_start,
                                  &selected_end)) {
        if (start) *start = 0;
        if (end) *end = 0;
        return NULL;
    }
    if (start) *start = selected_start;
    if (end) *end = selected_end;
    const char *value = nax_accessible_text(self);
    const char *begin = g_utf8_offset_to_pointer(value, selected_start);
    const char *finish = g_utf8_offset_to_pointer(value, selected_end);
    return g_strndup(begin, (gsize) (finish - begin));
}

static void nax_accessible_text_init(AtkTextIface *iface) {
    iface->get_text = nax_accessible_get_text;
    iface->get_character_at_offset = nax_accessible_get_character_at_offset;
    iface->get_character_count = nax_accessible_get_character_count;
    iface->get_caret_offset = nax_accessible_text_get_caret_offset;
    iface->set_caret_offset = nax_accessible_text_set_caret_offset;
    iface->get_n_selections = nax_accessible_text_get_n_selections;
    iface->get_selection = nax_accessible_text_get_selection;
    iface->add_selection = nax_accessible_text_add_selection;
    iface->remove_selection = nax_accessible_text_remove_selection;
    iface->set_selection = nax_accessible_text_set_selection;
}

static void nax_accessible_get_value(AtkValue *value,
                                     gdouble *numeric,
                                     gchar **text) {
    NaxAccessible *self = NAX_ACCESSIBLE(value);
    if (numeric) *numeric = g_ascii_strtod(self->value ? self->value : "0", NULL);
    if (text) *text = g_strdup(nax_accessible_text(self));
}

static AtkRange *nax_accessible_get_value_range(AtkValue *value) {
    (void) value;
    return atk_range_new(0.0, 100.0, NULL);
}

static gdouble nax_accessible_get_value_increment(AtkValue *value) {
    (void) value;
    return 1.0;
}

static void nax_accessible_value_init(AtkValueIface *iface) {
    iface->get_value_and_text = nax_accessible_get_value;
    iface->get_range = nax_accessible_get_value_range;
    iface->get_increment = nax_accessible_get_value_increment;
}

static void nax_accessible_widget_origin(gint *origin_x, gint *origin_y) {
    *origin_x = 0;
    *origin_y = 0;
    if (!g_nax_widget) return;
    GdkWindow *window = gtk_widget_get_window(g_nax_widget);
    if (!window) return;
    gdk_window_get_origin(window, origin_x, origin_y);
}

static void nax_accessible_get_extents(AtkComponent *component,
                                       gint *x,
                                       gint *y,
                                       gint *width,
                                       gint *height,
                                       AtkCoordType coord_type) {
    NaxAccessible *self = NAX_ACCESSIBLE(component);
    gint origin_x = 0;
    gint origin_y = 0;
    if (coord_type == ATK_XY_SCREEN) {
        nax_accessible_widget_origin(&origin_x, &origin_y);
    }
    if (x) *x = self->x + origin_x;
    if (y) *y = self->y + origin_y;
    if (width) *width = self->w;
    if (height) *height = self->h;
}

static gboolean nax_accessible_contains(AtkComponent *component,
                                        gint x,
                                        gint y,
                                        AtkCoordType coord_type) {
    NaxAccessible *self = NAX_ACCESSIBLE(component);
    gint origin_x = 0;
    gint origin_y = 0;
    if (coord_type == ATK_XY_SCREEN) {
        nax_accessible_widget_origin(&origin_x, &origin_y);
    }
    return x >= self->x + origin_x && y >= self->y + origin_y &&
           x < self->x + origin_x + self->w &&
           y < self->y + origin_y + self->h;
}

static gboolean nax_accessible_grab_focus(AtkComponent *component) {
    NaxAccessible *self = NAX_ACCESSIBLE(component);
    if (!self->actionable || !self->enabled) return FALSE;
    nax_gtk_a11y_activate(self->x + self->w / 2, self->y + self->h / 2);
    return TRUE;
}

static AtkLayer nax_accessible_get_layer(AtkComponent *component) {
    (void) component;
    return ATK_LAYER_WIDGET;
}

static void nax_accessible_component_init(AtkComponentIface *iface) {
    iface->get_extents = nax_accessible_get_extents;
    iface->contains = nax_accessible_contains;
    iface->grab_focus = nax_accessible_grab_focus;
    iface->get_layer = nax_accessible_get_layer;
}

static void nax_gl_area_init(NaxGLArea *self) {
    (void) self;
}

static void nax_gl_area_class_init(NaxGLAreaClass *klass) {
    GtkWidgetClass *widget_class = GTK_WIDGET_CLASS(klass);
    gtk_widget_class_set_accessible_type(widget_class, NAX_TYPE_ACCESSIBLE);
    gtk_widget_class_set_accessible_role(widget_class, ATK_ROLE_PANEL);
}

static NaxAccessible *nax_root_accessible(void) {
    if (!g_nax_widget) return NULL;
    AtkObject *object = gtk_widget_get_accessible(g_nax_widget);
    if (!object || !NAX_IS_ACCESSIBLE(object)) return NULL;
    return NAX_ACCESSIBLE(object);
}

static void nax_text_emit_caret_moved(NaxAccessible *self, gint offset) {
    g_signal_emit_by_name(ATK_OBJECT(self), "text-caret-moved", offset);
}

static void nax_text_emit_selection_changed(NaxAccessible *self) {
    g_signal_emit_by_name(ATK_OBJECT(self), "text-selection-changed");
}

// Selection state is keyed by the same semantic path Nax publishes in its
// accessibility JSON. Keeping the path (rather than a raw object pointer) lets
// the getters stay correct while the tree is rebuilt, and lets the setter
// resolve the AtkText object that should emit caret/selection signals.
void nax_gtk_set_a11y_selection(const char *path, int byte_anchor,
                                int byte_caret, int active) {
    const char *next_path = path ? path : "";
    gboolean next_active = active ? TRUE : FALSE;
    gboolean was_valid = g_nax_selection.valid;
    gboolean old_active = was_valid && g_nax_selection.active;
    gboolean path_changed = !was_valid ||
                            g_strcmp0(g_nax_selection.path, next_path) != 0;
    NaxAccessible *root = nax_root_accessible();
    NaxAccessible *old_target = (root && g_nax_selection.path)
        ? nax_accessible_find_by_path(root, g_nax_selection.path)
        : NULL;
    NaxAccessible *new_target = root
        ? nax_accessible_find_by_path(root, next_path)
        : NULL;
    gint next_anchor = byte_anchor;
    gint next_caret = next_active ? byte_caret : -1;
    gboolean preserve_ranges = FALSE;
    if (new_target) {
        const char *value = nax_accessible_text(new_target);
        next_anchor = nax_text_clamp_byte_offset(value, byte_anchor);
        if (next_caret >= 0) {
            next_caret = nax_text_clamp_byte_offset(value, byte_caret);
        }
        if (next_active && next_caret >= 0) {
            gint range_start = next_anchor < next_caret ? next_anchor
                                                        : next_caret;
            gint range_end = next_anchor < next_caret ? next_caret
                                                      : next_anchor;
            preserve_ranges = !path_changed && range_start < range_end &&
                              nax_text_ranges_match(range_start, range_end);
        }
    }
    gboolean anchor_changed = !was_valid ||
                              g_nax_selection.byte_anchor != next_anchor;
    gboolean caret_changed = !was_valid ||
                             g_nax_selection.byte_caret != next_caret;
    gboolean active_changed = !was_valid || old_active != next_active;
    gboolean changed = path_changed || anchor_changed || caret_changed ||
                       active_changed;

    if (old_target && old_active && path_changed) {
        nax_text_emit_selection_changed(old_target);
    }

    g_free(g_nax_selection.path);
    g_nax_selection.path = g_strdup(next_path);
    g_nax_selection.byte_anchor = next_anchor;
    g_nax_selection.byte_caret = next_caret;
    g_nax_selection.active = next_active;
    g_nax_selection.valid = TRUE;
    if (!new_target) {
        if (path_changed || !next_active) nax_text_ranges_clear();
    } else if (!next_active || next_caret < 0 ||
               next_anchor == next_caret) {
        nax_text_ranges_clear();
    } else if (!preserve_ranges) {
        nax_text_ranges_reset_single(
            next_anchor, next_caret, nax_accessible_text(new_target));
    }

    if (!new_target || !changed) return;
    if (next_active && next_caret >= 0 &&
        (path_changed || caret_changed || active_changed)) {
        nax_text_emit_caret_moved(
            new_target,
            nax_text_byte_to_character_offset(
                nax_accessible_text(new_target), next_caret));
    }
    nax_text_emit_selection_changed(new_target);
}

void nax_gtk_set_a11y_json(const char *json) {
    if (!json) return;
    g_free(g_nax_pending_json);
    g_nax_pending_json = g_strdup(json);
    NaxAccessible *root = nax_root_accessible();
    if (!root) return;
    const char *cursor = json;
    NaxA11yNode *node = parse_node(&cursor);
    if (!node) {
        fprintf(stderr, "native: could not parse _NAXUI_A11Y JSON for AT-SPI\n");
        return;
    }
    nax_accessible_apply(root, node);
    nax_accessible_announce_new_live(ATK_OBJECT(root));
    nax_node_free(node);
}

GtkWidget *nax_gtk_area_new(void) {
    GtkWidget *widget = GTK_WIDGET(g_object_new(NAX_TYPE_GL_AREA, NULL));
    g_nax_widget = widget;
    return widget;
}

void nax_gtk_prepare_a11y(void) {
    NaxAccessible *root = nax_root_accessible();
    if (!root) {
        fprintf(stderr, "native: custom GTK accessible could not be created\n");
        return;
    }
    atk_object_set_name(ATK_OBJECT(root), "NaxUI native surface");
    atk_object_set_description(ATK_OBJECT(root), "NaxUI semantic controls");
    atk_object_set_role(ATK_OBJECT(root), ATK_ROLE_PANEL);
    if (g_nax_pending_json) nax_gtk_set_a11y_json(g_nax_pending_json);
}
