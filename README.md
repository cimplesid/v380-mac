# OpenV380 — a fast, native macOS app for V380 / V380 Pro and iCSee cameras

OpenV380 is a lightweight macOS menu-bar app for **V380** and **V380 Pro** IP cameras
(Macrovideo / `*.nvdvr.net` devices). One click gives you the **live feed**; another
gives you the **SD-card recordings** — with a real timeline, playback, fast scan, PTZ,
and the camera's light. No ads, no account login, no slow splash screen.

It talks to the camera the same way the official app does — over V380's cloud relay —
so it works **from anywhere with an internet connection**, not just on your home Wi-Fi.

It also supports **iCSee / XMEye** cameras (Xiongmai firmware) — same features, connected
directly on your local network, or from anywhere through the iCSee cloud. See [iCSee cameras](#icsee-cameras).

> Not affiliated with, endorsed by, or connected to V380, Macrovideo, iCSee, Xiongmai, or any camera
> manufacturer. These names are used only to describe the cameras this app interoperates with.

## Features

- ✅ **Live view** in a floating, always-on-top window — one click on the menu-bar icon, or the global shortcut **⌃⌥V**
- ✅ **Multiple cameras** — add as many as you like in Settings, switch between them with tabs (or keys **1–9**), and watch them all at once in the **All** grid (key **0**); double-click a tile to open that camera
- ✅ **SD-card recordings** — a 24-hour timeline (motion / alarm / normal, colour-coded), clip list, and seek
- ✅ **Fast playback** — **1×–32×** (16×/32× scan by keyframes)
- ✅ **Download a clip** as a standard **.mp4** — 15s / 30s / 1m / 5m, a **custom length** (decimals like 2.5 min), or to the end. No re-encoding, so it's fast and lossless
- ✅ **Bulk download a date range** — every recording across the dates you pick, saved as individual `.mp4` files into a folder (resumable — it skips files already downloaded)
- ✅ **Digital zoom & pan** on live and recordings — pinch/scroll to zoom, drag to pan, double-click to reset
- ✅ **PTZ** (pan/tilt) via a press-and-hold d-pad, for cameras with motors
- ✅ **Camera light** (white LED / floodlight) toggle
- ✅ **Mute / unmute** live audio (off by default)
- ✅ **Talk through the camera** — two-way audio like V380 Pro's talk button: click the mic (or press **T**) and your Mac's microphone plays on the camera's speaker
- ✅ **Works from anywhere** — connects through V380's cloud with just your Device ID + password, no LAN requirement, no RTSP/ONVIF setup, no account
- ✅ **Private by design** — credentials stay in the macOS Keychain; video streams to memory and is never written to disk (except clips you explicitly export)

- ✅ **iCSee / XMEye cameras** — live, recordings, playback, downloads, PTZ, light, audio and talk, on the local network or remotely

Roadmap:

- ✅ **iCSee over the internet** — XMCloud by serial number (P2P or relay), with a LOCAL (red) / REMOTE (green) badge
- ⬜ Live audio (currently encrypted with an uncracked key on the tested model)

## Download

Grab `OpenV380.app` from the [Releases](../../releases) page, or build from source below.
The release build is ad-hoc signed (not notarized), so on first launch **right-click the
app → Open** to get past Gatekeeper. It contains no credentials — those live only in your
Keychain, entered on first run.

## Requirements

- macOS 13 or later
- Swift toolchain (Xcode command-line tools) to build
- Your camera's **Device ID** and **device password** (shown in the V380 Pro app under the
  camera's name — this is the camera's own password, **not** your V380 account password)

## Build & install

```sh
./build-app.sh
```

This builds a release binary, wraps it in `OpenV380.app`, signs it, and copies it to
`~/Applications/OpenV380.app`. Launch it from there (it lives in the menu bar).

To build a distributable, ad-hoc-signed zip for a GitHub release instead:

```sh
./build-app.sh release      # writes build/OpenV380-<version>.zip
```

On first launch, enter your **Device ID** and **device password**. They're saved to the
Keychain; you never enter them again. To add more cameras, open **Settings → Cameras → Add Camera**
(or **Add Camera…** in the menu-bar icon's right-click menu).

> If macOS blocks the first launch because it isn't notarized, right-click the app →
> **Open**, or allow it under **System Settings → Privacy & Security**.

## How it works

OpenV380 is a clean-room Swift reimplementation of the V380 (Macrovideo) TCP protocol.
Highlights, in case they help the next person:

- **Cloud relay:** a small signed HTTP request to V380's dispatch server returns a relay
  IP; the app then logs in and streams through it (device ID + device password only — no
  account needed).
- **Login:** command `1167`; newer firmware needs the header version byte `31`, the device
  ID as the username, and a specific password encoding. The app auto-probes and remembers
  what works, which sidesteps the common "wrong username" wall on new firmware.
- **Live video:** H.264/H.265, decoded with VideoToolbox via `AVSampleBufferDisplayLayer`.
  Frames on newer devices are AES-encrypted with a per-session key.
- **Recordings:** the "segment" search/playback protocol (`361`/`363`), including the cloud
  (MR-server) command layouts and the relay's `2000` keep-alive frames.
- **Controls:** PTZ, light, etc. are 16-byte control packets on the live stream socket.
- **Talk (two-way audio):** a second relay socket logs in with command `377` (reply `477`/`1000`),
  reusing the live session's ticket. Microphone audio goes out as 8 kHz IMA-ADPCM blocks
  (505 samples → 256 bytes) in `1013` packets, AES-encrypted with the session key on newer
  firmware, with a `188` keep-alive every 3 s. Layouts follow the current V380 Pro app's
  native library.

### A note on audio

On the camera tested, recorded audio is encrypted silence (the camera stores no sound on
the SD card), and live audio is encrypted with a key that isn't the video key. OpenV380
plays audio when it can decode it and stays silent (rather than blasting static) when it
can't. Cracking live-audio encryption is an open item.

## iCSee cameras

In **Settings → Cameras → Add Camera**, set **Camera type** to **iCSee / XMEye** and enter:

- **IP address** — in the iCSee app under the camera's settings → network, or in your router's
  device list. Give the camera a fixed IP (DHCP reservation) in your router so it doesn't change.
- **Port** — `34567` (the default; leave it).
- **Username** — usually `admin`.
- **Device password** — the camera's own password, *not* your iCSee account password. On many
  cameras it is empty.

- **Remote access (away from home)** — optional. With this on, OpenV380 connects through the
  iCSee cloud by the camera's serial number first, and falls back to the camera's IP address if
  the cloud can't be reached; with it off, it uses the IP address only. Save once while on the camera's network: OpenV380 reads the
  serial from the camera. The iCSee cloud refuses cameras with an empty password, so if yours has
  none OpenV380 asks for one and sets it (the iCSee phone app then asks for it once).

The live view shows **LOCAL** (red) or **REMOTE** (green). Remote viewing uses the SD stream: the
cloud relay manages about 1 Mbit/s. Connecting remotely takes about 10 s. The camera allows only a
few remote sessions at once, and a closed one lingers for about 35 s, so rapid reconnects can be
refused for a minute.

How it works: iCSee cameras speak Xiongmai's **DVRIP / Sofia** protocol on TCP `34567` — a
20-byte header followed by JSON commands, with MD5-based "Sofia" password hashing. Live video
(`OPMonitor`), PTZ (`OPPTZControl`), the white light (`Camera.WhiteLight` config), two-way
audio (`OPTalk`, G.711 A-law), SD-card listing (`OPFileQuery`) and playback/download
(`OPPlayBack`) are all implemented natively. Layouts follow
[OpenIPC/python-dvr](https://github.com/OpenIPC/python-dvr) and
[go2rtc's dvrip package](https://github.com/AlexxIT/go2rtc/tree/master/pkg/dvrip).

Testing a camera from the command line:

```sh
swift build
.build/debug/v380probe --icsee 192.168.1.50 admin '' 10 live.h264        # live → file
.build/debug/v380probe --icsee 192.168.1.50 admin '' --list 2026-11-27   # SD-card recordings
.build/debug/v380probe --icsee 192.168.1.50 admin '' --talk              # chime on the speaker
.build/debug/v380probe --icsee 192.168.1.50 admin '' 5 x.h264 --ptz left # pan for 1 s
.build/debug/v380probe --icsee 192.168.1.50 admin '' --light on
```

## Troubleshooting

**iCSee: "Can't reach the camera"** — check the IP address and that the Mac is on the same
network, or turn on Remote access. **"Busy with other remote connections"** — wait a minute. **"Locked this Mac out"** — too many wrong passwords; wait a few minutes or reboot
the camera.

**Login fails, "wrong password", or it's stuck on "camera appears offline" (code 1002):**
newer V380 cameras are assigned a *random device password* that only the V380 Pro app
knows, so you often have to set your own first. In **V380 Pro → the gear icon on the camera
→ Password → Change Device Password**, set a password you know, then enter that in OpenV380.

- This is the camera's own **device password**, not your V380 **account** password.
- Leave **Username** as your **Device ID** — OpenV380 detects the right one automatically.
- Over the cloud relay, a wrong username or password is reported as code `1002`, which can
  look like the camera is offline even when it isn't.

## Credits

Built on the reverse-engineering work of others, with thanks:

- [PyanSofyan/V380Decoder](https://github.com/PyanSofyan/V380Decoder)
- [prsyahmi/v380](https://github.com/prsyahmi/v380)
- [felipemarques/camera-v380decoder](https://github.com/felipemarques/camera-v380decoder)
- [OpenIPC/python-dvr](https://github.com/OpenIPC/python-dvr) and [AlexxIT/go2rtc](https://github.com/AlexxIT/go2rtc) (iCSee / DVRIP)
- [ramazansancar/xmeye-wrapper](https://github.com/ramazansancar/xmeye-wrapper) (iCSee cloud / XMCloud NAT and XMIP)

## License

[MIT](LICENSE). Use at your own risk. This project accesses only cameras you own and
control, using your own credentials.
