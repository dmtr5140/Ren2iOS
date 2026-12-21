#ifndef REN2IOS_ENTRY_BRIDGE_H
#define REN2IOS_ENTRY_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

int launcher_main(int argc, char **argv);
int ren2ios_entry_main(int argc, char **argv);
void ren2ios_lock_landscape_for_game(void);

#ifdef __cplusplus
}
#endif

#endif
