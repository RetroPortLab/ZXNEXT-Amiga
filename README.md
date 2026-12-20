# NEXTAmiga: Amiga cores for the ZX Spectrum Next KS2 and KS3

NEXTAmiga turns a ZX Spectrum Next KS3 (board Issue 5) into a Commodore Amiga.
It is a port of MiSTer's Minimig core, by Tyke. This is version 0.12.80.

There are two cores; install both, side by side.

## Download

Get the newest **`NEXTAmiga`** zip from the [Releases page](https://github.com/RetroPortLab/ZXNEXT-Amiga/releases)
(the source here is 0.12.80; a release zip may be a version or two behind it).
It holds two ready-built core folders, `Amiga` and `Amiga AGA`. Copy both into
`/machines/` on the Next's SD card, add your Kickstarts and disks to `/amiga/`
(below), and start them from the cores screen. You only need Vivado if you want
to build the cores yourself.

## Quick start

1. Copy the `Amiga` and `Amiga AGA` folders from the zip into `/machines/` on the Next's SD card.
2. Make a folder `/amiga/` on the card and put your Kickstart ROMs in it (none are included;
   the names are listed under [Floppies, hard disks and Kickstarts](#floppies-hard-disks-and-kickstarts)).
   Add your `.adf` floppies, `.hdf` hard disks and CD32 discs there too.
3. Hold **C** while doing a hard reset of the Next, choose a core and flash it. Do the same
   for the other core.
4. Start a core from that screen. It boots straight to Kickstart.
5. Open the menu with the Next's **Drive** button (or **F12** on a PS/2 keyboard, or
   **Start + Z** on a 6-button pad). Pick a floppy on **DF0**, or a **Machine** and a hard
   disk, then **Apply changes and reset**.

Nothing needs setting for a first try: a new card starts as an A500 (A500 core) or an A1200
(AGA core), with the HDMI settings that have shown a picture on every screen tried.

## Help me

### Which core, and which machine?

Use the **A500 core** for A500-era floppy games and demos: its 68000 is cycle exact, so
anything fussy about timing behaves. Use the **AGA core** for A1200 software, hard disks
with WHDLoad, AmigaVision and CD32.

The **Machine** line sets everything in one go. These are the machines and what each is best for:

| Core | Machine | What it is | Best for |
| --- | --- | --- | --- |
| A500 | A500 | Kickstart 1.3, 512K chip + 512K slow | Floppy games and demos from the A500's main years. The one to try first |
| A500 | A500+ | Kickstart 2.04, 1 MB chip | Later floppy titles that ask for 1 MB of chip RAM |
| A500 | A600 | Kickstart 2.05, 1 MB chip | Hard disks on the A500 core (this Kickstart has the disk driver) |
| A500 | A500 + 1 MB | 1 MB chip + 1 MB slow | The few games and demos that want the most memory an A500 took |
| AGA | A500 | 68000, Kickstart 1.3 | A quick A500 without changing core; for fussy titles use the A500 core |
| AGA | A600 | 68000, Kickstart 2.05 | Older software from a hard disk |
| AGA | A1200 | 68020, 2 MB chip | AGA floppy games and demos, as a stock A1200 ran them |
| AGA | A1200 + 1 MB fast RAM | The same with fast RAM | Workbench 3.1 and WHDLoad games from a hard disk |
| AGA | CD32 | The CD32 console | CD32 discs (it needs the CD32 Kickstart and extended ROM) |
| AGA | Bananas | 68020 turbo, 2 MB chip, 64 MB Pi memory, everything at its fastest | AmigaVision and big WHDLoad collections, on a Next with the Pi fitted |
| AGA | Banana Split | The same machine at normal speed, 4 MB Pi memory | Games that misbehave or run too fast on Bananas |
| AGA | Baby Bananas | Bananas with 1 MB slow RAM, no Pi memory | Bananas on a Next with no Pi |
| AGA | Yankee | An A1200 set to NTSC, 60 Hz | American software at its proper speed |
| both | Custom | Whatever you set by hand | Appears when you change Kickstart, chipset, memory or CPU yourself |

If a game fails on one machine, the usual fixes are: a slower machine (Banana Split in
place of Bananas, A1200 in place of either), the other core, or a different Kickstart.

### Setting up AmigaVision

AmigaVision is a ready-made hard disk of games and demos with its own menu. It runs on the AGA core.

1. **Kickstart:** put an A1200 Kickstart 3.1 in `/amiga/` as `kick_a1200.rom` (or `kick31.rom`).
2. **Hard disk:** copy AmigaVision's hard disk image (`.hdf`) to the SD card. It is a large
   file: a file over 4 GB needs an exFAT partition or card (see [SD card layout](#sd-card-layout)).
   If your download has a second image for saved games, copy that too.
3. **Machine:** start the AGA core, open the menu and set **Machine** to **Bananas**
   (**Baby Bananas** if your Next has no Pi).
4. **Disks:** pick the main image on **DH0**, and the saves image on **DH1** if you have one.
5. Choose **Apply changes and reset**. AmigaVision boots to its menu. With Bananas the core
   first starts the Pi memory, which takes a few seconds and says so on screen.

Good to know:

- **A game runs wrongly or too fast:** switch the Machine to **Banana Split** and try again.
- **The screen goes blank when the menu or a game starts:** see the next section. The quickest
  fix is **Force PAL**.
- **A steadier menu:** AmigaVision's own menu is an interlaced screen. In its **Options**
  choose **Launcher Res**, then **medium**, for a menu that is not interlaced.

### No picture, or the picture drops out (HDMI)

Screens differ in what they accept. Work down this list and stop when the picture holds.

1. **Nothing at all when the core starts.** If you can use a VGA screen, the menu is there
   too, and settings can be changed from it.
2. **Kickstart or Workbench shows, but the screen goes blank when a game or AmigaVision starts.**
   Turn on **Force PAL** (menu, Drives and system). The core then always sends 720 x 576 at
   50 Hz and never changes mode, which is the signal the most screens hold on to. American
   (NTSC) software runs about a sixth slower with it on.
3. **Still blank, or you want NTSC at its proper speed.** Try the **HDMI timing** choices on
   the Video page, in this order:

   | HDMI timing | What it sends | Try it when |
   | --- | --- | --- |
   | classic | The picture in step with the Amiga, frame by frame | First. It is the setting a new card starts with |
   | exact (experimental) | Every frame and line at exactly the standard length | A screen refuses classic. The picture blinks when a program turns interlace on or off |
   | progressive | The standard number of lines, with lines a touch longer or shorter | A screen refuses the other two |
   | interlaced | Interlaced screens as 576i or 480i | A TV, for the sharpest interlaced picture. Many PC monitors show nothing |

4. **NTSC screens only are blank.** On the Drives and system page, change **NTSC clock**
   between NTSC and PAL. Some screens accept one and not the other.
5. **No sound, or a screen that wants plain DVI.** **HDMI audio** is on the Controls and
   audio page; turning it off sends DVI, which a few displays take more readily.

**If you can't see the menu to change a setting,** put the card in a PC and edit the settings
file in `/amiga/` with a text editor: `amiganext.cfg` for the A500 core, `amiganext_aga.cfg`
for the AGA core. Add or change these lines, one per line:

| Line | What it sets |
| --- | --- |
| `forcepal=1` | Force PAL on |
| `hdmitiming=2` | HDMI timing: 0 progressive, 1 interlaced, 2 classic, 3 exact |
| `ntscclk=0` | NTSC clock: 0 PAL, 1 NTSC |
| `hdmimute=0` | No gap in the HDMI signal when the mode changes (0 is the default) |

On an Amiga screen that will not show at all, hold both mouse buttons while the Amiga
starts: Kickstart's Early Startup screen appears, a plain screen from which you can boot
without the startup-sequence.

For anything else (no sound, a floppy that won't boot, joysticks, CD32), see
[Troubleshooting](#troubleshooting).

## What's new

**New in 0.12.80:** A tidier start: the start-up screen now shows a banana while the Pi memory
loads, in place of the test read-outs, and the core starts sooner. The HDMI read-out has gone
from the Video page. The 68020's **Cache test** setting is now remembered, and a new card starts
with it at *no chip RAM*.

**New in 0.12.79:** **Force PAL** on the System page. When it is on, the Amiga always runs PAL
frames, even when a program asks for NTSC, so HDMI stays at 720 x 576, 50 Hz and never changes mode.
NTSC software then runs about a sixth slower, as it did on a PAL Amiga. It is off unless you turn it on.

**New in 0.12.78:** A fourth **HDMI timing** choice, **exact** (experimental). It sends every
frame and every line at exactly the standard length, by keeping the HDMI clock in step with the
Amiga. It is for screens that reject the other three. It covers normal and interlaced screens, PAL
and NTSC (NTSC needs **NTSC clock** set to NTSC); anything else is sent as *progressive* sends it.
The picture blinks when a program turns interlace on or off.

**New in 0.12.77:** A guide for showing AmigaVision on a screen that stays blank (now in
"Help me"). The menu computer now does its
divisions in software, which frees room in the AGA core; nothing changes in use.

**New in 0.12.76:** The Pi memory now starts the careful way. The core talks to the Pi and listens to
its answers: it waits for a Pi that is still starting up, logs in if it has to, checks the memory
program arrived whole, and says which step failed if one does (hold any key to carry on without it).
It only does this when a Pi is fitted and the machine uses its memory (Bananas, Banana Split, or
Extra RAM set to 1M fast); otherwise the Pi is left alone. Choosing such a machine in the menu starts
the Pi memory when you apply it.

**New in 0.12.75:** Four tuned machines on the AGA core's Machine line: **Bananas** (everything at its
fastest, with the Pi memory: the one for AmigaVision), **Banana Split** (the same machine at normal
speed, for games Bananas upsets), **Baby Bananas** (Bananas for a Next with no Pi) and **Yankee**
(an American A1200 at 60 Hz). A new install now starts with no HDMI gap and classic HDMI timing,
the settings that showed a picture on every screen tried.

**New in 0.12.74:** After the core starts or changes screen mode, the HDMI picture now comes back in a
third of a second (it was two and a half), with the sound silent a little longer. Screens that gave
up during the long gap and showed "no signal" now get a picture. `hdmimute=0` in the settings file
still removes the gap completely.

**New in 0.12.72:** Two settings for screens that show no HDMI picture at all, set by editing the
settings file on the SD card: `hdmimute=0` and `hdmiinfo=1`. Try one at a time.

**New in 0.12.71:** NTSC screens over HDMI, interlaced ones especially, now keep almost exactly to the
standard timing, so fussier monitors and TVs show them.

**New in 0.12.70:** The core waits a little longer before switching between its PAL and NTSC clocks,
so a screen that briefly flicks between the two no longer blanks HDMI. The Video page also shows
more about the HDMI picture (its size and how often HDMI has restarted).

**New in 0.12.68:** NTSC screens over HDMI now keep much closer to the standard 480p timing,
so monitors that showed nothing for AmigaVision's menu (and other NTSC screens) show them.
Interlaced NTSC screens are now recognised too, for **HDMI timing** *interlaced* (480i).

**New in 0.12.67:** the Video page shows what the HDMI output is doing (**HDMI seen**): the
mode it sends now, the Amiga's line length and frame lengths, and how often the mode has
changed (Enter on the line starts counting again). If a screen stays blank, open the menu on
the VGA output and send a photo of the Video page.

**New in 0.12.66:** HDMI goes quiet for about two and a half seconds whenever the picture
changes mode (PAL to NTSC, normal to interlaced, and so on), so every screen locks on to the
new mode afresh. Some monitors stayed blank after AmigaVision switched to its NTSC menu.

**New in 0.12.65:** a picture on every screen. **HDMI timing** on the Video page now has
three settings:
- **progressive** (the default): everything as 576p or 480p, which every TV and monitor
  shows. Interlaced screens such as AmigaVision's menu are shown steady, the second field
  placed between the lines of the first.
- **interlaced**: interlaced screens as 576i or 480i, the sharpest on a TV; many PC
  monitors show no picture with it.
- **classic**: the timing of 0.12.61 and before.

**New in 0.12.64:** steadier Pi memory with AlpineNext (AGA core). The Pi program now runs
ahead of everything else on the Pi, so AlpineNext's own services no longer hold it up, and it
keeps its pins set as they should be. AlpineNext's tape player is stopped while the Amiga uses
the Pi; switch the Next off and on to have it back.

**New in 0.12.63:** interlaced screens (AmigaVision's menu, Workbench in interlace) are now
sent as real interlaced HDMI, 576i or 480i. The TV or monitor puts the two fields
together, so the picture is sharp and steady instead of soft and flickering, and TVs that
check the timing accept it. Other screens stay 576p or 480p. If a screen will not show
576i or 480i, set **HDMI timing** on the Video page to *classic*.

**New in 0.12.62:** HDMI now keeps to the exact standard 576p and 480p timing (625 and 525
lines in every frame), including for interlaced screens such as AmigaVision's NTSC menu.
TVs that check the timing strictly and showed no picture should now show it. If a screen
that worked before does not, set **HDMI timing** on the Video page to *classic*.

**New in 0.12.61:** back to 0.12.56, as it was. The HDMI changes made after it are taken out.

**New in 0.12.56:** NTSC screens over HDMI work on more TVs and monitors. When the Amiga
shows an NTSC screen (NTSC games, AmigaVision's menu), it now runs from a true NTSC clock, as a
real NTSC Amiga does, so the 720x480 picture is at the standard rate. Before, some screens
stayed black (the sound still played on the audio jack). NTSC games also run at their proper
60 Hz speed. If a screen worked before and not now, set **NTSC clock** to *PAL* on the
Drives and system page to go back to the old behaviour.

**New in 0.12.55:** fixed a solid block (a sprite) showing in some games, such as
Turrican II, on the AGA core with 68020 turbo and fast chip RAM. The 68020's cache now
keeps only the program from chip RAM, not its data, as on a real A1200.

**New in 0.12.54:** the cores screen shows photos of a real Amiga 500 and Amiga 1200 instead of drawings.

**New in 0.12.53:**
- **Drive sounds** (Drives and system page, both cores): the click of a floppy drive's
  head as it steps, quiet or loud, through HDMI and the audio jack. Off by default.
- **Folders of any size** in the file lists. A folder with thousands of disks now lists
  them all, sorted, folders first; typing a letter jumps to the first folder, or else the
  first file, starting with it.
- **Button remap by pressing the button.** The Controls and audio page lists the Amiga
  joystick's functions (fire 1, fire 2, the four directions and the CD32 pad's buttons)
  with the pad buttons that do them. Choose one, press Enter, then press the pad button
  that should do it: for example fire 1 on A, or Up (jump) on C. Four **Key** lines put
  an Amiga key on a pad button the same way, and **Default buttons** puts everything back.

**New in 0.12.52:** a **Cache test** line on the Drives and system page (AGA core), for
tracking down a game that shows a stray block on screen with 68020 turbo and fast chip
RAM. It turns off one part of the 68020's cache at a time, from the next reset, and goes
back to *normal* when the Next is switched off. Leave it on *normal* otherwise.
The cores screen entry credits the port to Tyke again.

**New in 0.12.51:** the core is renamed **NEXTAmiga**.

**New in 0.12.50:** every partition on a card. A card's second, third and fourth
partitions now show in the file lists beside its first, so an exFAT partition for large
hard disk files can sit next to the FAT32 one the Next boots from, on the same card.

**New in 0.12.49:** **CD speed** on the Drives and system page (AGA core, for a CD32):
normal, 2x, 4x or maximum, changed at once and kept in the config file (`cdspeed`).
Normal is the CD32's own drive. Faster settings shorten loading; a title that plays video
or music from the disc in step with the drive may skip with them.

Also in 0.12.49: the Pi memory board is only offered to the Amiga beside the 1 MB fast
RAM (*Extra RAM: 1M fast*). With *none* or slow RAM, or on a stock machine preset, it was
the Amiga's first fast RAM, and every program ran from it at the speed of the Pi link.

**New in 0.12.48:** a cache four times the size for the 68020 (AGA core): 4096 words in
place of 1024, so far more of a real program stays in it. The words are in the block RAM
that the CD32's sector buffer uses, which the cache has whenever the machine is not a
CD32; a CD32 runs without the cache. The second look-ahead of 0.12.45 has gone (it did
next to nothing); the first, and the eight recent words, are as they were.

**New in 0.12.47:** the cores screen entry (`core.cfg`) credits the port as the startup screen does.

**New in 0.12.46:** eight "recent words" in front of the 68020's cache (AGA core, 68020
turbo). The look-ahead answers the next word of a program in one clock, but not the top
of a loop, a variable or the stack. The last eight words that had to wait are now kept
in registers with their addresses, and a read of any of them is answered in one clock.

**New in 0.12.45:** more for the 68020's cache (AGA core, 68020 turbo).
- **Chip RAM is cached too**, so programs that run from chip RAM gain as those in fast RAM
  did. Whatever the blitter or the disk writes there is dropped from the cache as it is
  written. Not on a CD32. *68020 chip RAM: at bus speed* (Drives and system) turns it off
  along with the fast path.
- **A second look-ahead**: besides the next word of the program, the cache has the word
  after the last data read ready, for a one-clock answer.

**New in 0.12.44:** a **Drives and system** page in the menu, for settings the core had
but the menu did not:
- **Floppy speed** normal or turbo (turbo loads faster; some disks will not load with it).
- **Floppy drives**: DF0 only, or DF0 and DF1.
- **TV standard**: PAL or NTSC.
- **Controllers**: joysticks or CD32 pads, for games on other machines that read the pad's
  extra buttons (a CD32 always has pads).
- **68020 chip RAM** and **68020 Kickstart** (AGA core): fast, or at bus speed for software
  that depends on the timing.

Floppy speed and controllers change at once; the others are used from the next reset. All
are kept in the config file. The page takes the place of the main menu's *Exit menu* line:
Esc or the menu button closes the menu.

**New in 0.12.43:** a faster 68020 turbo (AGA core). The cache now looks ahead: while
the CPU finishes one access it reads the word the next access will most likely want (the
next word of the program, or the second half of a long word), and answers that access
in one clock instead of two.

**New in 0.12.42:** the 64 MB Pi board's ROM is now run by Kickstart. In 0.12.40 and
0.12.41 `+64M Pi` gave no Pi memory at all: the ROM had no boot entry, and Kickstart
does not load a board's ROM without one.

**New in 0.12.41:** the startup check screen now shows the version, and on the AGA core
whether the Pi memory is ready (`ready, 4 MB` or `64 MB`, `did not start`, `no Pi found`).
The Pi program is started while that screen is up, so starting takes no longer.

**New in 0.12.40:** the 64 MB Pi board no longer slows programs down (AGA core, `+64M Pi`).
Kickstart puts a Zorro III memory board in front of the 1 MB fast RAM, so programs loaded
into the slow Pi memory. The board now has a small ROM of its own, which Kickstart runs
when it configures the board: it adds the memory at priority -5, after the fast RAM and
before chip RAM. Programs run from the 1 MB fast RAM as with `+4M Pi`, and the 64 MB
takes what does not fit. The first 64 KB of the board hold the ROM, so the Amiga sees
1 MB + 63.9 MB of fast RAM.

**New in 0.12.39:** a little more speed for the 68020's cache and the Pi link (AGA core).
- The cache keeps a word through a write of one of its bytes (it dropped the word before,
  so the next read went back to the memory). This helps the 1 MB fast RAM as well as the
  Pi memory.
- The Pi link no longer waits for the pins to settle before a step in which no pin
  changes (the next word of the stream it last read from).
- The link's two waits can be set in the config file, to find what a given Next and Pi
  can do: `pi_setup` (clocks of 35 ns the pins settle before each step) and `pi_latch`
  (clocks from the Pi's answer to taking its data). Both are 9 as before; smaller is
  faster, too small gives wrong data. See [Pi memory](#pi-memory).

**New in 0.12.38:** a cleaner audio jack. The jack's DAC now sends its seven levels as
pulse widths, with exactly one rising and one falling edge every sixteen clocks whatever
the sound, and with dither. The stream of single bits it replaces had a number of edges
that followed the sound, which a real output pin turns into faint tones in quiet
passages. The level at the jack is unchanged. HDMI sound is not affected (it never went
through this DAC).

**New in 0.12.37:** a choice of Pi board, and Pi writes that do not hold the CPU up (AGA core).
- The menu's **Extra RAM** line now offers each setting twice when the Pi program has
  64 MB and the CPU is a 68020: `+4M Pi` and `+64M Pi`. Kickstart uses the 64 MB board
  (Zorro III) *before* the 1 MB fast RAM, so with it programs load into the slow Pi memory;
  it uses the 4 MB board (Zorro II) *after* the 1 MB, so programs run from the fast RAM
  and the Pi memory takes what does not fit. `+4M Pi` is the default: choose `+64M Pi`
  for what needs the room. The setting is kept (`pi64m` in the config file).
- A write to Pi memory goes into a queue of sixteen and the CPU carries on; the Pi link
  works through the queue behind it. Reads see every write before them.

**New in 0.12.36:** 64 MB of Pi memory (AGA core, 68020 or 68020 turbo). The Pi board is
now a 64 MB Zorro III board, which Kickstart puts at $40000000, with the 1 MB fast RAM
still in front of it: 2 MB chip + 65 MB fast. The menu's Extra RAM line says `+64M Pi`.
As 68000 or 68010, which cannot reach it, the board is the 4 MB one as before. The Pi
needs 64 MB free (a Pi Zero has 512 MB). The memory is as slow as before per word; the
cache and the read streams are what make it usable.

**New in 0.12.35:** more memory slots for the CPU. In a 7 MHz cycle that the chipset does
not use, the memory controller now takes a CPU access at three more points, not only at
the one fixed slot, so an access that arrives off the beat waits less (about 6 % more in
the core's test loop).

**New in 0.12.34:** a cache for the 68020 (AGA core, **68020 turbo**). The last 1024 words
read from Kickstart, the 1 MB fast RAM and the Pi memory are kept in the FPGA, and a read
of one of them is answered in 70 ns in place of the memory's 141 ns, or the Pi's
microseconds. Loops run from the cache; programs in Pi memory gain most. Chip RAM is not
cached (the blitter and the disk write there). Plain **68020** runs as before.

**New in 0.12.33:** the menu's hard disk line no longer counts as errors the commands a
hard disk does not have (such as `A1`, the system's probe for a CD-ROM drive at every
start): the red `IDE ... err A1` bar was a false alarm. Real read and write errors still show.

**New in 0.12.32:** faster, sturdier Pi memory (AGA core).

- **Read streams:** the Pi keeps sending the words that follow the one just read, for the
  program's code and for its data separately, and the core holds the next word of each
  ready. A program running from Pi memory finds most of its next instruction words, and
  the second half of every long word, already there.
- **A pause on the Pi no longer loses the memory:** the core waits up to 2.4 seconds for
  the Pi (it was 0.3) before it gives the board up, and the Pi program locks itself into
  memory.
- **A Pi card of its own** needs the new `pi/sdcard/piram.img`. The old one still works
  with this core, and the new one with older cores, without the streams.

**New in 0.12.31:** sound.

- **HDMI:** the 48 kHz samples come from a real resampling filter (224 taps): flat to
  20 kHz and 74 dB down from 28 kHz, so nothing above the audio band folds back into it.
  CD32 CD audio goes through it too.
- **LED filter:** the Amiga's own 12 dB/octave Butterworth filter at 3.3 kHz.
- **Audio jack:** a second-order sigma-delta output, with much less noise under quiet
  passages. It is about 4 dB quieter than before, the headroom this kind of output needs.
- **Stereo mix** (Controls and audio page): off, 25%, 50% or mono, for headphones.

**New in 0.12.30:** a faster 68020 (AGA core). An access to fast RAM, to Kickstart, or to
chip RAM in turbo now takes one 7 MHz cycle (141 ns) where it took two: the request
reaches the memory controller in the clock it is made, in time for that cycle's CPU slot,
and the answer comes straight back. The core's own test loop runs about a third faster.

**New in 0.12.29:** the menu shows the Pi memory board (AGA core). **Extra RAM** reads, for
example, `1M fast + 4M Pi` while the Pi's memory program is running, and with that line
selected the bar at the bottom says `Pi memory: running, 4 MB`, `did not start` (the Pi
answered but the program is not running), `stopped`, or `no Pi console found`.

**New in 0.12.28:** HDMI for screen modes with 27-31 kHz lines (DblPAL, DblNTSC, Multiscan,
Euro72 and other programmable-beam modes). They are sent over HDMI with the Amiga's own
timing, at a 28.375 MHz pixel clock, with sound: for example DblPAL as about 1032 x 565
total at 49 Hz. Nothing is scaled, so the monitor has to accept the mode; most computer
monitors do, a TV may not. The screen blanks for a moment at each change, and a change
takes about four frames to be recognised. PAL and NTSC screens are sent as before.

**New in 0.12.27:** Next keyboard (thanks to Roman Romanchuk): **Extend + a letter** types the
symbol on that key's Symbol Shift legend (`- = + ^ : ? / * ~ | \ { } < > [ ] _`),
**Extend + True Video** is Tab and **Extend + Delete** is Del. **Symbol Shift is now Alt and
Graph is Ctrl** (they were the other way round). Key codes are queued, so a Shift sent
together with a key is no longer lost. See [Controls](#controls).

**New in 0.12.26:**

- **Sound:** Paula's output is filtered before it is sent: the A500's fixed 4.4 kHz filter
  (A500 core only), the LED filter, which follows the power LED as on a real Amiga, and a
  low-pass filter ahead of the 48 kHz HDMI samples. HDMI sound is cleaner.
- **VGA:** screen modes with 27-31 kHz lines (DblPAL, DblNTSC, Multiscan, Euro72) go
  straight to the VGA connector at their own timing instead of being line-doubled, so
  they show at full width on a multisync monitor.
- **CPU (AGA core):** in 68020 mode all Kickstart reads take the fast memory path, and
  **68020 turbo** also reads chip RAM data that way (before, it was the same as 68020).

**New in 0.12.25:** the Pi memory board answers at the address Kickstart really gives it
($600000-$9FFFFF after the 1 MB board, or $200000-$5FFFFF alone). Before, half of its
4 MB did not respond, which broke programs once they used more than 2 MB of it
(WHDLoad "Error during resload_Relocate").

**New in 0.12.24:** hard disk images larger than 4 GB read and write correctly past the
4 GB point. Before, anything stored beyond 4 GB came back as data from the start of the
image (seen as WHDLoad "bad loadfile hunk" on some games of a large collection).

**New in 0.12.23:** NTSC screens are now sent as standard 720 x 480p timing (858 pixel
clocks on every line). A second pixel clock, 26.75 MHz, is used for NTSC so that standard
lines stay exactly in step with the Amiga; before, lines were 866 or 865 clocks long,
which some monitors showed wavy or refused. The screen blanks briefly at each PAL/NTSC change.

**New in 0.12.22:** more timing margin on the Pi memory link (occasional wrong data on real hardware showed as WHDLoad "bad loadfile hunk").

**New in 0.12.21:** fixes a build error in 0.12.19 and 0.12.20 (a name declared twice in the top level).

**New in 0.12.20:** Pi memory works with AlpineNext (the KS3's Pi system) as well as
NextPi: the core logs in on the Pi's console (root / nextpi), uses AlpineNext's `/ram`
disk, and takes the pins of AlpineNext's SPI link only once its own program is running.
The FPGA now drives the Pi's pins only after that program has announced itself.

**New in 0.12.19:** Pi memory (AGA core). The Next's Raspberry Pi Zero becomes a 4 MB
Zorro II memory board, so the A1200 has 2 MB chip + 5 MB fast RAM: enough for WHDLoad's
"ShadowMem" and AmigaVision. It works with NextPi as it is: the core types a small
program into NextPi's console and starts it. See [Pi memory](#pi-memory).

**New in 0.12.18:** 480p is sent as a 4:3 picture (CEA VIC 2), so screens that follow
the HDMI hints no longer stretch NTSC screens to 16:9 (otherwise set 4:3 on the screen).
The build no longer reports failed timing on the crossings between the Amiga and HDMI
clocks, which were never real failures.

**New in 0.12.17:** NTSC screens over HDMI. When the Amiga switches to NTSC (60 Hz),
as AmigaVision and many WHDLoad games do, HDMI now changes to 720 x 480 at 60 Hz
instead of losing the signal, and changes back to 720 x 576 for PAL. The screen goes
blank for a moment at each change while the monitor re-syncs. Screen modes of any
other shape (programmable-beam modes such as DblPAL or Multiscan) still have no proper
picture, but the HDMI signal now stays up.

**New in 0.12.16:** exFAT cards. `/amiga` can be on an exFAT card, which is how Windows
formats cards above 32 GB, so a large second card works without reformatting. The card
the Next boots from must still be FAT32, as NextZXOS needs. (NTFS is not supported.)

**New in 0.12.15** (0.12.8 to 0.12.15):

- **SD cards:** fussy cards are handled. Reads are retried and checked (CRC), and a
  card that keeps failing is restarted at a slower clock (14, then 7, then 3.5 MHz).
- **Pads:** wireless Mega Drive receivers such as the 8BitDo M30 2.4G work. **Start + Z**
  on a 6-button pad opens and closes the menu, and the pad or a joystick drives it.
- **Menu:** changes that restart the Amiga wait for **Apply changes and reset**, and
  long file names scroll on the selected line.
- **HDMI:** a new line length is only taken when two lines in a row agree, so the
  picture and sound can no longer be lost after a mode change.
- **Cores screen:** the version shows after the core's name.

**New in 0.12.7:** the VGA connector follows the Next's own display setting
(VGA, or RGB for SCART), the menu shows on 15 kHz RGB, the SCART picture is no
longer dark, HDMI keeps a picture in RGB mode, and `/amiga` can be on either SD card.

**New in 0.12.6:** hard disk images (`.hdf`) now boot, and sound over HDMI works.

**New in 0.12:** a redesigned menu (colour, icons, help bar), Eject for
floppies, CDs and hard disks, machine pictures and details on the cores screen,
and build fixes (see the [release notes](https://github.com/RetroPortLab/ZXNEXT-Amiga/releases)).

| Core | CPU | Chipsets | Machines | Best for |
| --- | --- | --- | --- | --- |
| A500 core | 68000, cycle exact | OCS, ECS | A500, A500+, A600 | Older games and demos that need exact 68000 timing |
| AGA core | 68020 (also runs as 68000) | OCS, ECS, AGA, CD32 | A500, A600, A1200, CD32 | A1200 games, WHDLoad, CD32 discs |

Both cores have:

- **Video:** HDMI at 720 x 576, 50 Hz (720 x 480, 60 Hz for NTSC screens; 27-31 kHz screen modes at their own timing), with sound; VGA at 31 kHz, or 15 kHz RGB for SCART.
- **Drives:** floppy disks (`.adf`) and hard disks (`.hdf`) from the SD card.
- **Input:** a PS/2 keyboard and mouse, the Next's own keyboard, and two joystick ports.
- **Menu:** an on-screen menu for disks, machine type, video and controls, with colour, icons and a help bar.
- **Cores screen:** a picture of the machine and its details on the Next's "Select Core" screen (SpecNext 26.11 system update).

## What you need

- A ZX Spectrum Next KS3, board Issue 5, with 4 MB of RAM.
- A Windows PC with AMD Vivado (the free edition covers the Next's XC7A35T FPGA).
- Your own Kickstart ROMs (none are included).
- An HDMI or VGA screen.
- Optional: a PS/2 keyboard and mouse (or a splitter cable for both), Atari-style joysticks, or Mega Drive 3- or 6-button pads.

### SD card layout

| Path | What goes there |
| --- | --- |
| `/machines/Amiga/core3.bit` + `core.cfg` + `core.nxi` | The A500 core (the folder name can be anything) |
| `/machines/Amiga AGA/core3.bit` + `core.cfg` + `core.nxi` | The AGA core |
| `/amiga/kick13.rom`, `kick204.rom`, `kick205.rom`, `kick31.rom`, `kick_a1200.rom` | Kickstarts, one per machine (`kick.rom` is the fallback) |
| `/amiga/kick40060.CD32` + `/amiga/cd32_ext.rom` | The CD32 Kickstart and extended ROM (or a 1 MB `cd32.rom` holding both, extended ROM first) |
| `/amiga/*.adf` | Floppy disks (subfolders are fine) |
| `/amiga/*.hdf` | Hard disk images |
| `/amiga/<any folder>/game.cue` + `.bin` files | CD32 discs, each `.cue` next to its `.bin` files (`.iso` also works) |
| `/amiga/amiganext.cfg`, `amiganext_aga.cfg` | Settings, written by each core |
| `/amiga/saves/` | CD32 game saves (created automatically) |

Amiga Forever's encrypted ROMs also work: put its `rom.key` in `/amiga/` too.

The `/amiga` folder can be on either of the Next's SD cards: the core uses the
card the Next boots from (SD0) if it has `/amiga`, otherwise the second card
(SD1). In the file lists, the top of a card shows the other card as a folder
(**SD card 0** / **SD card 1**), so disks can come from both.

Cards can be FAT32 or exFAT. The card the Next boots from has to keep FAT32 as its first
partition (NextZXOS needs it); exFAT can be a later partition on that card, or a second
card. Up to four partitions per card are read, and each one after the first shows at the
top of the file lists as a folder of its own (**SD card 0 part 2** and so on). `/amiga`
and the config file stay on a card's first partition. NTFS partitions are not read.

## Building the cores (Windows)

Each core takes Vivado roughly 10 to 20 minutes. The menu software comes
ready-built (`fw/fw.hex`), so Vivado is the only tool you need.

1. Unzip or clone this repository to `C:\amiganext` (so `C:\amiganext\vivado\build.tcl` exists).
2. Open **Vivado Tcl Shell** from the Start menu.
3. Type these lines, one at a time:

```
cd C:/amiganext/vivado
set argv {}; source build.tcl
set argv aga; source build.tcl
```

The second line builds the A500 core, the third the AGA core. A good build
ends with **0 Critical Warnings** and `NEXTAmiga: wrote ... (A500 core)` or
`(AGA core)`.

| Core | Output file |
| --- | --- |
| A500 | `C:\amiganext\vivado\build\amiganext.bit` |
| AGA | `C:\amiganext\vivado\build_aga\amiganext_aga.bit` |

- Always type the `cd` line first in a new Tcl Shell, or you get `couldn't read file "build.tcl"`.
- Type the commands in the Tcl Shell itself. `vivado -mode batch ... -tclargs aga` only works in a normal Command Prompt.
- `vivado\build_windows.bat` builds both cores in one go from a Command Prompt.
- Both cores can be built one after the other in the same Tcl Shell; each build starts from a clean design.
- The build uses the newer of `fw\fw.hex` (ready-built) and `fw\build\fw.hex` (your own firmware build).

## Installing on the Next

An Issue 5 board loads extra cores from files named `core3.bit`.

1. Copy `amiganext.bit` to `/machines/Amiga/core3.bit`, and `amiganext_aga.bit` to `/machines/Amiga AGA/core3.bit`.
2. Copy the `core.cfg` and `core.nxi` from `sdcard/machines/amiga/` and `sdcard/machines/amigaaga/` into those folders. `core.cfg` names the core and gives the maker, year and author; `core.nxi` is its picture. The "Select Core" screen of the 26.11 firmware shows both; older firmware shows only the name. Each build writes the version onto the end of the name in `core.cfg` (for example "Amiga A500 0.12.16"), so copy `core.cfg` again with each new `core3.bit`.
3. Copy your Kickstarts and disks into `/amiga/`.
4. Hold **C** while doing a hard reset, choose the core, and flash it. When updating, choose **Update** (or **Update and start**): the Next runs the copy in its flash, so a new `core3.bit` does nothing until it is flashed.
5. Start it from the same screen, or from NextZXOS with `.CORE`.

From firmware (`TBBLUE.FW`) 1.48 the Next compares the version inside `core3.bit` with the
core in its flash and shows when the file is an update. Cores up to 0.12.80 were built
without a proper version, which reads as a very high one (41.4D.47.41), so a newer
`core3.bit` may be shown as **older**: flash it once by hand with **Update**, and later
updates are recognised.

The menu's title bar shows the version (**NEXTAmiga 0.12.16**) on the left and the
core on the right (**A500**, **AGA** or **CD32**). To return to NextZXOS, hold the Next's **Reset** button for 2 seconds.

## The menu

Open it with the Next's **Drive** button, **Extend + Enter** on the Next
keyboard, or **F12** on a PS/2 keyboard. Cursor keys and Enter to choose, Esc to go back or close.

With a 6-button Mega Drive pad, **Start + Z** opens and closes the menu. The D-pad
moves (hold to repeat), **B** chooses and **C** goes back, the same as the other Next cores.
A 2-button joystick works too: fire 1 chooses, fire 2 goes back. The Amiga sees nothing
from the pads while the menu is open, nor afterwards until every button is released.

**Apply.** Machine, Kickstart, Chipset, memory, CPU and the hard disks (DH0, DH1) restart
the Amiga, so they are not acted on one at a time. Change as many as you like, then choose
**Apply changes and reset** (the Reset line changes to this while something is
waiting). Leaving the menu another way drops the changes. Floppy disks, the CD, Video and
Controls still take effect at once.

**Long names.** A file name too long for its line scrolls while that line is selected,
in the file lists and on the main menu.

The selected line has an orange bar; values that can be changed show arrows,
and Left/Right change them. The bar at the bottom says which keys do what on
the selected line, and turns red for a problem (no SD card, no Kickstart).

| Button | What it does |
| --- | --- |
| Drive | Opens or closes the menu |
| NMI, or a short press of Reset | Resets the Amiga |
| Reset held for 2 seconds | Reboots the Next to NextZXOS |

### Main menu

| Line | What it does |
| --- | --- |
| DF0 / DF1 | Pick a floppy (`.adf`). On CD32, the DF1 line becomes **CD** |
| DH0 / DH1 | Pick a hard disk (`.hdf`); restarts the Amiga |
| Machine | A stock Amiga in one go (below) |
| Kickstart | Pick a Kickstart by hand |
| Chipset | OCS, ECS, AGA, CD32 (AGA and CD32 on the AGA core only) |
| Chip RAM | 512K, 1M, 1.5M, 2M |
| Extra RAM | none, 512K slow, 1M slow, 1M fast (fast: AGA core). while the [Pi memory](#pi-memory) board is running, `+4M Pi` is added, and with a 68020 each setting comes a second time with `+64M Pi`; select the line to see the Pi's state at the bottom |
| CPU | AGA core: 68000, 68010, 68020, 68020 turbo (turbo: chip RAM data on the fast path, and the cache) |
| Video | Scanlines, HDMI width and position, HDMI timing, VGA mode, status boxes |
| Controls and audio | Joystick port swap, HDMI audio, stereo mix (off, 25%, 50%, mono), the pad's buttons (press the button to set it), pad buttons as keys, default buttons |
| Drives and system | Floppy speed and drives, drive sounds, PAL or NTSC, the NTSC clock, Force PAL (always 50 Hz), joysticks or CD32 pads, the 68020's fast chip RAM and Kickstart, the CD32's drive speed |
| Reset Amiga | With changes waiting this reads **Apply changes and reset**; Esc or the menu button closes the menu and drops them |

To eject a floppy, CD or hard disk, press Delete on its line, or press Enter on it and choose **Eject** at the top of the file list (handy from a joypad). File lists show the folder you are in and a scroll bar, take folders of any size, and jump to the first entry starting with a letter you type. For a CD32 game that asks for another disc, choose the next disc's `.cue` the same way; the game sees the disc being swapped. Settings save themselves.

### Machine presets

One line sets chipset, memory, CPU and Kickstart, then restarts the Amiga.
Enter or Right picks the next machine, Left the previous one.

| A500 core | AGA core |
| --- | --- |
| A500: KS 1.3, 512K chip + 512K slow | A500: 68000, KS 1.3 |
| A500+: KS 2.04, 1 MB chip | A600: 68000, KS 2.05 |
| A600: KS 2.05, 1 MB chip | A1200: 2 MB chip |
| A500 + 1 MB: 1 MB chip + 1 MB slow | A1200 + 1 MB fast RAM |
| Custom | CD32 |
| | Bananas: 68020 turbo, 2 MB chip, Pi memory (64 MB), fast chip RAM and Kickstart |
| | Banana Split: 68020, 2 MB chip, Pi memory (4 MB), chip RAM and Kickstart at bus speed |
| | Baby Bananas: Bananas with 1 MB slow RAM, for a Next with no Pi |
| | Yankee: an A1200 set to NTSC (60 Hz), on the NTSC clock |
| | Custom |

Changing Kickstart, chipset, RAM or CPU by hand switches to **Custom**, which
keeps exactly what you set. A new SD card starts as an A500 (A500 core) or an
A1200 (AGA core).

## Floppies, hard disks and Kickstarts

**Floppies.** Pick an `.adf` on DF0 or DF1 and it boots straight away; swap
disks mid-game the same way. Long file names work, up to 128 characters.
Disks are writable unless the file is read-only on the card.

**Hard disks.** Pick an `.hdf` on DH0 or DH1, which restarts the Amiga. RDB
images and plain partition images both work, up to about 2 GB.

- Hard disks need a Kickstart with the A600/A1200 IDE driver: on the A500 core use the
  A600 ROM (2.05 or 3.1 A600, e.g. `kick31.rom` with the A600 machine preset); on the AGA
  core the A1200 3.1 ROM. Kickstart 1.3 and the A500/A2000 3.1 ROM cannot boot from them.
- Images whose filesystem is not in the Kickstart (PFS3, SFS) need an RDB with the
  filesystem stored in it.
- For WHDLoad games, build the hard disk image on a PC (for example with WinUAE):
  install Workbench and WHDLoad, unpack the `.lha` archives onto it, then copy the `.hdf` to `/amiga/`.

**Kickstarts.** The Machine presets find Kickstarts by these names in `/amiga/` (or `/machines/amiga/`):

| Machine | Names tried, in order |
| --- | --- |
| A500 | `kick13.rom`, `kick34005.rom`, `kick.rom` |
| A500+ | `kick204.rom`, `kick37175.rom`, `kick20.rom`, `kick.rom` |
| A600 | `kick205.rom`, `kick37350.rom`, `kick31.rom`, `kick.rom` |
| A1200 | `kick_a1200.rom`, `kick31.rom`, `kick40068.rom`, `kick.rom` |
| CD32 | `cd32.rom` (1 MB), or `kick40060.CD32` plus `cd32_ext.rom` |

You can also pick any `.rom` on the **Kick** line, which makes the machine
Custom. 256 KB, 512 KB and 1 MB ROMs work, and so does the A1000 boot ROM.

## CD32 (AGA core)

CD32 mode works like a real CD32: AGA chipset, 2 MB of chip RAM, no extra
memory, and the CD32's Akiko chip with its CD drive.

1. Put the CD32 ROMs in `/amiga/`: `kick40060.CD32` and `cd32_ext.rom` (the extended ROM, renamed), or one 1 MB `cd32.rom`.
2. Copy each game's `.cue` and all its `.bin` files into one folder under `/amiga/`.
3. In the menu, choose **Machine: CD32**.
4. On the **CD:** line, pick the game's `.cue`.
5. Wait about 10 seconds: like a real CD32, the drive "spins up", then the CD32 animation plays and the game loads.

**CHD images** can't be played directly (the Next's menu CPU is too slow to
unpack them). Convert them on a PC with MAME's `chdman`: put
`tools\chd2cue.bat` next to `chdman.exe` and your `.chd` files and run it, or
drag `.chd` files onto it. One game by hand:

```
chdman extractcd -i game.chd -o game.cue
```

**Saves.** Each game's CD32 save memory goes in `/amiga/saves/`, written a few
seconds after a game saves, and when you open the menu.

**Controller.** Plug a Mega Drive 6-button pad (or a 2-button joystick) into
the Amiga joystick port (Next port 2 by default).

| CD32 pad | Mega Drive pad | 2-button joystick |
| --- | --- | --- |
| Red | B | Fire 1 |
| Blue | C | Fire 2 |
| Green | A | |
| Yellow | X | |
| Left shoulder | Y | |
| Right shoulder | Z | |
| Play | Start or Mode | |

CD music plays through HDMI and the Next's audio out, mixed with the Amiga's sound.

## Video options

HDMI is 720 x 576 at 50 Hz for PAL screens and 720 x 480 at 60 Hz for NTSC ones, in the
standard timing that every TV accepts (interlaced screens too, unless **HDMI timing** is set
to *interlaced*: then they are sent as 576i or 480i). The KS3 has no memory free for a frame buffer, so there is no 720p or
1080p scaling (which also keeps the delay to a few lines).

| Option | Choices | Notes |
| --- | --- | --- |
| Scanlines | off, light (25%), medium (50%), dark (75%) | On HDMI and 31 kHz VGA; the menu itself is never dimmed |
| HDMI width | 720 px, sharp; fit all 754 px | Sharp shows 720 of the Amiga's 754 pixels 1:1. Fit squeezes in the whole width, but fine hires detail can lose a column here and there |
| HDMI position | -17 to +17 | Sharp mode only: moves which 720 pixels you see. Enter re-centres |
| HDMI timing | progressive, interlaced, classic, exact | **progressive** sends 576p or 480p in the standard timing. **interlaced** sends interlaced screens as 576i or 480i: sharpest on a TV, but many PC monitors show nothing. **classic** (the default) is the timing of 0.12.61 and before, which has shown a picture on every screen tried **exact** (experimental) sends every frame and line at exactly the standard length, with the HDMI clock kept in step with the Amiga; the picture blinks when interlace goes on or off (`hdmitiming=0`, `1`, `2` or `3` in the config file) |
| VGA | as Next; 31 kHz; 15 kHz RGB | **as Next** (the default) follows the Next's own setting in `/machines/next/config.ini`: `scandoubler=0` (RGB) gives 15 kHz RGB for a SCART TV or arcade monitor (composite sync on the VGA HSYNC pin), otherwise 31 kHz VGA. A choice made here is not saved, so each launch follows the Next again. In 15 kHz RGB mode the menu shows on the SCART screen; HDMI shows the picture without it |
| Status boxes | on, off | The coloured boxes at the top left (see Troubleshooting) |

**HDMI audio** is on the Options page. Turning it off sends plain DVI, which some displays accept more readily.

## Controls

**Next keyboard.** Letters, digits, Space and Enter work as labelled, plus:

| Next key | Amiga key |
| --- | --- |
| Caps Shift | Shift |
| Symbol Shift | Alt |
| Graph | Ctrl |
| True Video / Inv Video | Left / right Amiga |
| Break | Esc |
| Edit | Help |
| Delete | Backspace |
| Extend + 1 to 0 | F1 to F10 |
| Extend + Enter | Opens the menu |
| Extend + True Video | Tab |
| Extend + Delete | Del |
| Extend + J | `-` |
| Extend + L | `=` |
| Extend + K | `+` |
| Extend + H | `^` |
| Extend + Z | `:` |
| Extend + C | `?` |
| Extend + V | `/` |
| Extend + B | `*` |
| Extend + A | `~` |
| Extend + S | `\|` |
| Extend + D | `\` |
| Extend + F | `{` |
| Extend + G | `}` |
| Extend + R | `<` |
| Extend + T | `>` |
| Extend + Y | `[` |
| Extend + U | `]` |
| Extend + Space | `_` |

Extend + a letter types the symbol on that key's Symbol Shift legend (US Amiga keymap).

**PS/2 keyboard.** Standard layout. F11 or Insert = Help, the Windows keys = Amiga keys, F12 = menu.

**PS/2 mouse.** Plug it straight into the Next's PS/2 socket, or use a
keyboard/mouse splitter cable. It's found at start-up and when plugged in
later, and works as the Amiga mouse in port 1.

**Joysticks.** Atari-style 1- and 2-button joysticks and Mega Drive pads work,
including wireless Mega Drive receivers such as the 8BitDo M30 2.4G. Both ports are always
scanned as Mega Drive pads (joystick pin 7 is the pad select line), and a 6-button pad's
extra buttons reach the Amiga in every mode.

- Next port 2 is the Amiga's joystick port (port 2). Next port 1 is the mouse port (port 1).
- Nearly every game reads the joystick port only, so plug your stick into Next port 2.
- To use Next port 1 for the joystick instead, set **Joysticks** on the Options page to "Next 1 = Amiga 2".
- In the mouse port, pressing fire switches the port to the joystick; a mouse click switches it back.

**Moving the pad's buttons.** On the **Controls and audio** page, each of the
Amiga joystick's functions has a line showing the pad buttons that do it
(Fire 1: B, Fire 2: C, Up: Up and so on).

1. Move to the function, for example **Fire 1**, and press Enter. The line shows
   "press a button".
2. Press the pad button that should do it, for example **A**. Many games jump with
   Up: put **Up** on a button the same way.
3. Delete on the line puts that function back on its own button; Esc cancels.

**Pad buttons as Amiga keys.** The four **Key** lines put an Amiga key on a pad
button: press Enter, press the Amiga key (on either keyboard), then press the pad
button. Delete clears the line.

**Default buttons** puts every button back as it was. A moved button is no
longer seen as itself. Settings are saved and apply to the joystick port only.

## Troubleshooting

**Status boxes.** Ten small boxes at the top left show the core's health. They
are on until the menu software starts, then follow the **Status boxes** video option.

| Box | Meaning |
| --- | --- |
| 1 | Blinks blue and white once a second: the core and video are running |
| 2 to 9 | A start-up code in binary (green = 1, grey = 0) |
| 10 | Red: the menu CPU has crashed |

| Start-up code | Meaning |
| --- | --- |
| 0x01 | Menu software started |
| 0x02 / 0x42 | SD card mounted / not found |
| 0x05 / 0x45 | Kickstart found / not found |
| 0x80 and up (box 2 green) | Running normally |

| Problem | What to try |
| --- | --- |
| No picture at all | Check the status boxes appear; try VGA; try another HDMI screen |
| No picture on VGA, or on a SCART TV | The VGA connector follows the Next's own video setting (VGA or RGB); set that in NextZXOS and restart the core, or set **VGA** in the Video menu (shown over HDMI while the core is on 31 kHz). 31 kHz VGA is 50 Hz (PAL Amiga), which some VGA monitors refuse |
| No sound over HDMI | HDMI audio must be on (Options page); check the screen plays HDMI sound; the Next's audio jack always has sound |
| "Put kick.rom in /amiga/" | Copy a Kickstart to `/amiga/`, or pick one on the **Kick** line |
| Floppy doesn't boot | Check the name ends in `.adf` and the menu shows it on DF0 |
| Joystick does nothing | Use Next port 2, or swap ports on the Options page |
| Files won't load, or the card isn't found | The core retries and slows a card that fails by itself; if one still won't work, try another card and report the make |
| A menu change did nothing | Machine, Kickstart, chipset, memory, CPU and hard disk changes wait for **Apply changes and reset** |
| CD32 stays on the animation | Check the extended ROM is there (`cd32_ext.rom`) and the CD: line shows a `.cue` |
| Build stops at "couldn't read file" | Type `cd C:/amiganext/vivado` first in the Tcl Shell |

### AmigaVision, and screens with no picture

See [Help me](#help-me) near the top: setting up AmigaVision, and what to try when an HDMI screen shows nothing or drops out.

## Limits and coming soon

- **CPU:** the AGA core's 68020 isn't cycle exact; use the A500 core for timing-sensitive demos and games.
- **Memory:** 4 MB in total: at most 2 MB chip + 1 MB fast (A1200), or 1 MB chip + 1 MB slow (A500 core). With the Pi, the AGA core adds 4 MB or 64 MB of (slower) fast RAM.
- **HDMI:** 576p (PAL) or 480p (NTSC) only, with no scaling to 720p or 1080p. Programmable-beam screen modes (DblPAL, Multiscan, Euro72) are sent at their own timing on HDMI and VGA, which the monitor must accept.
- **CD images:** CHD isn't supported directly; convert to `.cue`/`.bin`.
- **Archives:** `.lha` files must be unpacked onto a hard disk image on a PC.
- **CD32 FMV:** needs the SD card to keep up with double-speed CD (300 KB/s); if FMV stutters, try a faster SD card or CPU: 68020 turbo.

Coming soon:

- [ ] Raspberry Pi accelerator: the Next's Pi (a Pi Zero 2 W or newer) as the Amiga's CPU, PiStorm/Emu68 style.
- [ ] CHD CD images unpacked on the fly by the Pi.

# For developers

## Core pictures (`core.nxi`)

The cores screen shows `core.nxi` from the core's folder. It is a 512-byte palette (256 entries, 2 bytes each as nextreg 0x44 takes them), then 258 x 108 pixels at 8 bits, column by column, each column from the top: 28,376 bytes. Entries 0-15 are the screen's fixed colours and 227 is transparent. `tools/mknxi.py picture.png core.nxi` makes one from any PNG or BMP (resized to 258 x 108); `tools/mknxi.py -d core.nxi preview.png` shows one. The two pictures (an A500 and an A1200, `assets/core_a500.png` and `assets/core_aga.png`) are drawn by `tools/draw_a500.py` and `tools/draw_a1200.py`, each laid out from a straight-on photo of the real machine.


## Simulation (Linux)

```
sim/build.sh                     # A500 core: verilator (pip install verilator), clang, g++
AGA=1 sim/build.sh               # AGA core: also pip install pyghdl (TG68K VHDL -> Verilog)
sim/hdmi_test.sh                 # 576p HDMI output at the real clock ratio
HDMI_DEFS=-DHDMI_FIT sim/hdmi_test.sh
HDMI_MM_AFTER=1200000 HDMI_DEFS=+define+SRC_NTSC sim/hdmi_test.sh   # NTSC source -> 480p
HDMI_DEFS=+define+SRC_SWITCH sim/hdmi_test.sh                      # PAL/NTSC/odd changes
sim/cd32_test.sh game.cue        # CD32: Akiko commands and sector DMA from a CD image
python3 pi/test_linux.py         # the NextPi build of the Pi program, in an ARM emulator
```

`sim/build.sh` builds the firmware and a small 68000 test ROM, makes a FAT32
SD image with a test `.adf` and `.hdf`, then simulates the core booting. It
checks chip, slow and fast RAM, a floppy track through disk DMA, a hard disk
sector through Gayle IDE, every 4-word AGA chip read, Paula audio, the PS/2
mouse, joystick buttons mapped to keys, and decodes the HDMI stream like a TV
(TMDS/TERC4, packet ECC, audio clock regeneration, every pixel). On the AGA core it also
runs the Pi memory: the firmware types the Pi program into a model of NextPi's console,
the testbench checks it against `pi/build/anpiram` and runs `pi/piram.c` against a model
of the Pi's GPIO pins, and the test ROM autoconfigures and tests the 4 MB board.

To rebuild the firmware (`fw/`), you need clang and ld.lld: `make -C fw`, then
copy `fw/build/fw.hex` to `fw/fw.hex`.

## Pi memory

On the AGA core, a Next with the Raspberry Pi Zero accelerator fitted gets 64 MB more
fast RAM, or 4 MB (the menu's Extra RAM line chooses; always 4 MB as 68000 or 68010), kept in the Pi's own memory:

- **Nothing to set up.** With AlpineNext or NextPi on the Pi's card (as the Next ships),
  the core starts a small program on the Pi each time it boots: it logs in on the Pi's
  serial console (AlpineNext's default root / nextpi) and types the program in (base64),
  into `/ram` or `/tmp`. A changed root password stops this. This takes about a second. The Amiga
  then sees a second board after the 1 MB one: 4 MB, Zorro II, at $600000, or with
  `+64M Pi` 64 MB, Zorro III, at $40000000.
- **Slower than the other RAM.** Each access goes over the Pi's GPIO pins and waits for
  the Pi, many times slower than the 1 MB board; words read one after another are faster
  (the Pi sends them on ahead), and writes wait in a queue while the CPU carries on.
- **4 MB or 64 MB.** As the 4 MB board (`+4M Pi`, the default) AmigaOS uses the 1 MB
  board first, so the Pi memory mostly holds what needs space rather than speed (WHDLoad's
  copy of the game's memory, for example). The 64 MB board (`+64M Pi`) has a ROM that adds
  its memory at priority -5, so there too the 1 MB board is used first.
- **After the Amiga:** the program keeps running on the Pi until the Next is switched
  off, and it takes over the pins of AlpineNext's SPI link (GPIO 7-11) and of NextPi's audio. Switch the Next off and on again before
  using NextPi features (TZX loading, SID music) in the Spectrum core.
- **No Pi, or no NextPi console:** the core carries on without it (2 MB chip + 1 MB fast).
- **Link timing.** `pi_setup=9` and `pi_latch=9` in `/amiga/amiganext_aga.cfg` are the
  link's waits in 35 ns clocks (0 to 15). They are safe as they are. Lower values make
  the Pi memory faster; if they are too low for the wiring, programs in Pi memory crash
  or load wrongly, and the values should go back up. The core reads them when it starts.
- **Is it running?** The menu's Extra RAM line shows `+64M Pi` (or `+4M Pi`), and the bar at the bottom gives the Pi's state when that line is selected.
- The serial console must be at NextPi's normal 115,200 baud (not changed with `.pisend -U`).
- **A Pi card of its own** works too: copy `pi/sdcard/` onto a FAT32 card for the Pi
  (a bare-metal build that starts at power-on, no NextPi).

The protocol is in `next/pi_bridge.v`; the Pi program is `pi/piram.c` (`pi/build.sh`
builds both forms and `fw/pi_prog.h`).

## How it is put together

```
rtl/minimig/   MiSTer Minimig chipset (MiSTeX's Vivado fixes; Akiko interrupt added)
rtl/fx68k/     fx68k 68000 core (A500 core)
rtl/tg68k/     TG68K 68000/68020 core, VHDL (AGA core)
rtl/cd32/      MiSTer Minimig-AGA's native Akiko, its host bridge, NVRAM, CD audio FIFO
next/          Next-specific parts written for this port:
  amiganext_top.v   board pins, clocks, HDMI, reboot-to-Next
  amiganext_core.v  CPU + chipset + memory + video + control CPU
  sram_ctrl.v       4 MB async SRAM in place of MiSTer's SDRAM controller
  cpu68k.v          fx68k on the chip bus (A500 core)
  cpu_tg68k.v       TG68K 68020, fast RAM, turbo, Akiko registers (AGA core)
  cd32.v            Akiko + CD audio + Akiko DMA on the SRAM CPU port
  host_soc.v        PicoRV32 control CPU (replaces MiSTer's ARM), SD burst reads
  linedoubler.v     15 kHz to 31 kHz (27-31 kHz modes pass through), plus scanlines in amiganext_core.v
  audio_filter.v    A500 and LED filters, stereo mix, 48 kHz resampling filter for HDMI, sigma-delta for the jack
  hdmi_576p.v       720x576p50 / 720x480p60 / own-timing HDMI from its own PLLs, line buffer, Next-style serialiser
  hdmi/hdmi_tx.sv   HDMI transmitter with audio (packets from hdl-util/hdmi)
  host_ide.v        Gayle IDE registers on the control CPU's host port
  pi_bridge.v       the Pi Zero as a memory board (64 MB Zorro III, or 4 MB Zorro II), over its GPIO pins
  next_io.v         membrane keyboard, joysticks and Mega Drive pads, PS/2, sigma-delta audio
  osd.v             MiSTer's OSD
fw/            control CPU firmware: SD card + FatFs, Kickstart loading, ADF
               floppy and HDF hard disk emulation (from Main_MiSTer), CD images
               and the CD32 drive model (from Main_MiSTer akiko_cd32.cpp), OSD
               menu, keyboard, mouse and joystick handling
vivado/        build script and KS3 Issue 5 constraints
sim/           Verilator testbenches, SD card model, 68000 test ROMs
tools/         lint, TG68K VHDL to Verilog, chd2cue.bat
```

On MiSTer an ARM Linux program loads the Kickstart, encodes floppy tracks,
emulates the CD32 drive and drives the OSD. The Next has no such processor,
so a PicoRV32 RISC-V CPU in the FPGA runs firmware that does those jobs over
the same host port.

Memory map in the 4 MB SRAM: chip RAM 0-2 MB, Kickstart 2-3 MB (a 1 MB ROM
fills it; a 512 KB ROM is mirrored at $E0), slow or fast RAM 3-4 MB. The SRAM
controller runs at 113.5 MHz with MiSTer's 16-step cycle: a 4-word chip read
(AGA) and a CPU slot (fast RAM, turbo, Akiko DMA) each 7 MHz cycle, with three more in a cycle the chipset leaves free.

## Licences

Minimig, fx68k, TG68K, Akiko, the OSD, the floppy, IDE and CD32 drive code and this port are GPL-3.0
(see `LICENSE`). The HDMI packet modules in `next/hdmi/` are MIT (hdl-util/hdmi,
Sameer Puri, `next/hdmi/LICENSE-MIT`). PicoRV32 is ISC, FatFs uses its own BSD-style licence
(`fw/fatfs/LICENSE.txt`). The board pin locations were taken from the ZX Spectrum
Next project's Issue 5 constraints (GPL-3.0). No Kickstart ROMs are included.

Credits: Minimig by Dennis van Weeren, Jakub Bednarski, Tobias Gubener, Rok
Krajnc, A.M. Robinson and others; MiSTer port by Alexey Melnikov (Sorgelig);
fx68k by Jorge Cwik; native CD32 Akiko and drive model from MiSTer's Minimig-AGA and Main_MiSTer; TG68K by Tobias Gubener; MiSTeX Vivado fixes by the MiSTeX developers; PicoRV32
by Claire Wolf; FatFs by ChaN; HDMI packets by Sameer Puri (hdl-util).
