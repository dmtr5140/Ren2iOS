#ifndef REN2IOS_ENTRY_BRIDGE_H
#define REN2IOS_ENTRY_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

int launcher_main(int argc, char **argv);
int ren2ios_entry_main(int argc, char **argv);
void ren2ios_lock_landscape_for_game(void);
void ren2ios_install_open_url_hook(void);
void ren2ios_set_keyboard_suppressed(int suppressed);
void ren2ios_set_host_dismissing(int dismissing);
void ren2ios_force_end_editing(void);
void ren2ios_ensure_game_window_key(void);

#ifdef __cplusplus
}
#endif

#endif
