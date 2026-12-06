// Platform/backend capability contract shared by native builds.

#ifndef NAXUI_PLATFORM_H
#define NAXUI_PLATFORM_H

#ifdef __cplusplus
extern "C" {
#endif

const char *nu_backend_name(void);
int nu_backend_runtime_verified(void);

// Desktop shell services.  Service ids are stable across backends.
#define NU_DESKTOP_SERVICE_MENU 0
#define NU_DESKTOP_SERVICE_DIALOG 1
#define NU_DESKTOP_SERVICE_NOTIFICATION 2
#define NU_DESKTOP_SERVICE_HOTKEY 3

// Menu kinds.
#define NU_DESKTOP_MENU_BAR 0
#define NU_DESKTOP_MENU_CONTEXT 1

int nu_desktop_supported(int service);
const char *nu_desktop_blocker(int service);

// The model is a tab-separated, depth-prefixed tree.  Returning 1 means the
// native menu was installed; 0 means the service is unsupported or the model
// was invalid.  Callers must not treat 0 as a silent success.
int nu_desktop_set_menu(int menu_kind, const char *model);
int nu_desktop_popup_context_menu(int x, int y);

int nu_desktop_open_file(const char *title, const char *extensions);
int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions);
const char *nu_desktop_last_path(void);
int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons);
int nu_desktop_message_result(void);

int nu_desktop_notify(const char *title, const char *body);

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token);
int nu_desktop_hotkey_unregister(int token);
int nu_desktop_hotkey_count(void);

#ifdef __cplusplus
}
#endif

#endif
