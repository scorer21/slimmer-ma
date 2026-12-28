# Slimmer for Music Assistant

This fork of [terba/slimmer](https://github.com/terba/slimmer) talks to
[Music Assistant](https://music-assistant.io) instead of Logitech Media Server.
Display, buttons, volume control and the menus stay the same; only the server
side changed (see `Server.cpp`).

* The player is still squeezelite. MA picks it up through its Squeezelite
  provider, and the player id is the MAC address, as before.
* Slimmer uses the MA HTTP API (`http://<host>:8095/api`). It needs a
  long-lived access token, created in the MA web interface under your profile.
  Pass it with `--matoken` or the environment variable `MA_TOKEN`.
* Menus: *Album Artists*, *All Artists*, *Albums* and *New Music* come from the
  MA library, *Browse* is the MA provider browser, *Favorites* are all library
  items marked as favorite, and *Radios* lists the radio stations and playlists
  of the library.
* `scripts/slimmer.service` and `scripts/slimmer.conf.sample` are for a
  systemd based system such as Raspberry Pi OS.

**Original description:** A user interface controller software for Logitech Media Server.

Basically it's a hub between LMS, LCDProc and standard linux keyboard events. For more information visit the [Slimmer wiki](https://github.com/terba/slimmer/wiki).

![Front](https://github.com/terba/slimmer/wiki/images/front.jpg)

## Quickstart

You can download binary packages for the [piCorePlayer image](https://sites.google.com/site/picoreplayer/home) running on a Raspberry PI from here. See [this wiki page](https://github.com/terba/slimmer/wiki/Building-a-player) for instructions.

## How to build

### Requirements

* a C++ build environment supporting C++11
* CMake 3.1.0+
* [lcdapi library with development files (headers)](https://github.com/spdawson/lcdapi)
* curl library with development files (headers)
* ICU library with development files (headers)

### Basic build process

```
git clone https://github.com/terba/slimmer.git
mkdir slimmer-build
cd slimmer-build
cmake -DCMAKE_BUILD_TYPE=Release ../slimmer
make
```

For embedded systems use the following cmake command to optimize for size:
```
cmake -DCMAKE_BUILD_TYPE=MinSizeRel ../slimmer
```

After a successful build you can find the executable named *slimmer* in the build directory.

For more information visit the [For developers wiki page](https://github.com/terba/slimmer/wiki/For-developers).

## Usage

You can configure Slimmer through command line arguments. For general usage see the [User manual](https://github.com/terba/slimmer/wiki/User-manual).

```
Usage:
   ./slimmer  [-v] [-s <ip or hostname>] [-p <number>] [-t <token>] [-l <ip or
              hostname>] [-P <number>] [-m <AA:BB:CC:DD:EE:FF>] [-f] [-o
              <0-100>] [-i <input device file>] [-e <single-byte encoding>]
              [-c <0-10>] [--] [--version] [-h]

Where: 
   -v,  --verbose
     be verbose

   -s <ip or hostname>,  --mahost <ip or hostname>
     Music Assistant host (default: localhost)

   -p <number>,  --maport <number>
     Music Assistant HTTP port (default: 8095)

   -t <token>,  --matoken <token>
     Music Assistant long-lived access token (default: environment variable
     MA_TOKEN)

   -l <ip or hostname>,  --lcdhost <ip or hostname>
     lcdproc host (default: localhost)

   -P <number>,  --lcdport <number>
     lcdproc port (default: 13666)

   -m <AA:BB:CC:DD:EE:FF>,  --mac <AA:BB:CC:DD:EE:FF>
     the player's MAC address (default: automatic, first interface)

   -f,  --fixedvolume
     volume control disabled

   -o <0-100>,  --volume <0-100>
     set volume on startup

   -i <input device file>,  --input <input device file>
     keyboard input device file (default: /dev/input/event0)

   -e <single-byte encoding>,  --encoding <single-byte encoding>
     the LCD's character encoding (default: ISO-8859-1)

   -c <0-10>,  --scrollspeed <0-10>
     text scrolling speed (default: 3)

   --,  --ignore_rest
     Ignores the rest of the labeled arguments following this flag.

   --version
     Displays version information and exits.

   -h,  --help
     Displays usage information and exits.


   Copyright (C) 2016-2017  Terényi, Balázs (terenyi@freemail.hu)

   This program comes with ABSOLUTELY NO WARRANTY. This is free software,
   and you are welcome to redistribute it under certain conditions. See
   LINCENSE file in the source distribution.
```

### Exiting

To exit from Slimmer press `Ctrl+c`.

### Run as a daemon

To run Slimmer as a daemon you can use and adapt [the init script](https://github.com/terba/slimmer/blob/master/scripts/slimmer) located in the *scripts* folder of the sources. It is meant to be used on Tiny Core style distributions (piCore, piCorePlayer), so it doesn't contain LSB headers used on more sophisticated distros.

## Raspberry Pi setup (Music Assistant)

`scripts/setup-pi.sh` turns a fresh Raspberry Pi OS Lite into a player: squeezelite on the USB sound card,
LCDd for a 20x4 HD44780 on I2C, rotary encoder and buttons through the kernel overlays `rotary-encoder` and
`gpio-key` (no pikeyd needed), slimmer as a systemd service, and the journal, `/var/log` and `/tmp` in RAM
to spare the SD card.

```
curl -fsSL https://raw.githubusercontent.com/scorer21/slimmer-ma/master/scripts/setup-pi.sh -o setup-pi.sh
sudo bash setup-pi.sh
```

`--input` takes a comma separated list of input devices, `all` opens every `/dev/input/event*`.
Relative events of a rotary encoder (`REL_X`) are handled like the left and right keys.

### Sendspin instead of squeezelite

`scripts/sendspin.sh` switches such a player to [Sendspin](https://github.com/Sendspin/sendspin-cpp-cli) and back.
squeezelite is only disabled, not removed. The package is the ARMv6 build of sendspin-cli 1.0.0, pinned by checksum.

```
curl -fsSL https://raw.githubusercontent.com/scorer21/slimmer-ma/master/scripts/sendspin.sh -o sendspin.sh
sudo bash sendspin.sh umstellen   # install, squeezelite off, Sendspin on
sudo bash sendspin.sh code        # shows the code when you start pairing the player in Music Assistant
sudo bash sendspin.sh fertig      # check the player id for slimmer, restart slimmer
sudo bash sendspin.sh zurueck     # back to squeezelite
```

If the switch fails, the script goes back to squeezelite by itself. Below 100 % Sendspin is much louder than
squeezelite, so slimmer starts with volume 35 instead of 70 (`START_VOLUME`). If the sound stutters, run
`umstellen` again with a larger `BUFFER_MS` (default 250). sendspin-cli saves every volume change to the SD card.

A USB sound card that only takes 16 bit gets a matching `audio-format` in `/etc/sendspin-cli.conf`, otherwise
sendspin-cli may accept 24 bit and stay silent. `umstellen` rewrites that file, so set your own format with
`AUDIO_FORMAT=flac:48000:16:2`.
