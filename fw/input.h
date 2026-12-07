#ifndef INPUT_H
#define INPUT_H

enum { MK_UP = 0x100, MK_DOWN, MK_LEFT, MK_RIGHT, MK_ENTER, MK_ESC, MK_BACK };
#define MK_KEY 0x200            // | Amiga raw code: a key captured for the controls menu
#define MK_PAD 0x400            // | JI_ input: a pad button heard for the controls menu

// joystick inputs that can be turned into Amiga keys, in Minimig _joy bit order
enum { JI_RIGHT, JI_LEFT, JI_DOWN, JI_UP, JI_FIRE1, JI_FIRE2, JI_X, JI_A, JI_Z, JI_Y, JI_START, JI_COUNT };
#define JOYMAP_NONE 0xFF        // the input stays itself
#define JOYMAP_JOY  0x80        // | JI_ input: the input does that joystick function instead
                                // (otherwise 0x00-0x67: the input is that Amiga key)

#define MISC_RGB15K      0x02
#define MISC_KICK1MB     0x08
#define MISC_DVI         0x04
#define MISC_CD32        0x10
#define MISC_MDPAD       0x20   // scan Mega Drive pads (pin 7 select)
#define MISC_REBOOT_NEXT 0x80

void input_init(void);
void input_poll(void);
void input_release_all(void);
int  input_menu_key(void);
int  input_take_menu_toggle(void);
int  input_take_reset(void);
void input_capture(int on);                      // menu: deliver the next key as MK_KEY | code
void input_listen(int on);                       // menu: deliver the next pad button as MK_PAD | input
void input_set_joymap(const uint8_t *map, int port);   // port: 0 = Next left, 1 = Next right
const char *amiga_key_name(uint8_t code);

#endif
