# OpenV380 — V380 Pro & iCSee / XMEye camera app for Mac and iPhone

**Watch your V380, V380 Pro, iCSee and XMEye security cameras on a Mac or an iPhone.** OpenV380 is
a free, open-source, native macOS menu-bar app, with a companion
[iPhone & iPad app](#iphone--ipad-app) built from the same code: live view, SD-card recordings,
playback, clip download, PTZ, the camera light and two-way talk, with no ads.

It covers **V380** and **V380 Pro** IP cameras (Macrovideo / `*.nvdvr.net` devices). One click
gives you the **live feed**; another gives you the **SD-card recordings**, with a real timeline,
playback, fast scan, PTZ and the camera's light. No ads, no account login, no slow splash screen.

It talks to the camera the same way the official app does — over V380's cloud relay —
so it works **from anywhere with an internet connection**, not just on your home Wi-Fi.

It also supports **iCSee / XMEye** cameras (Xiongmai firmware) — same features, connected
directly on your local network, or from anywhere through the iCSee cloud. See [iCSee cameras](#icsee-cameras).

> Not affiliated with, endorsed by, or connected to V380, Macrovideo, iCSee, Xiongmai, or any camera
> manufacturer. These names are used only to describe the cameras this app interoperates with.

## Camera support

| Feature | V380 / V380 Pro | iCSee / XMEye |
|---|:---:|:---:|
| Live view | ✅ | ✅ |
| HD / SD stream | ✅ ¹ | ✅ |
| Live audio (listen) | ✅ ² | ✅ |
| Recording audio (playback) | ✅ ² | ✅ |
| Talk (Mac mic → camera speaker) | ✅ | ✅ |
| PTZ (pan / tilt) | ✅ | ✅ |
| Camera light | ✅ | ✅ |
| SD-card recordings timeline | ✅ | ✅ |
| Playback with seek, 1×–32× | ✅ | ✅ |
| Clip & bulk `.mp4` download | ✅ | ✅ |
| Digital zoom & pan | ✅ | ✅ |
| On the local network | — ³ | ✅ |
| From anywhere (cloud) | ✅ V380 cloud | ✅ iCSee cloud ⁴ |
| LOCAL / REMOTE badge | ✅ (always remote) | ✅ |
| Detect Cameras on Wi-Fi | ✅ | ✅ |
| Set a password on a passwordless camera | ⚠️ unconfirmed ⁵ | ✅ |
| Change the camera password | ✅ | — |

¹ Some V380 cameras encrypt their SD stream with a key OpenV380 doesn't know; those switch to HD automatically.
² V380 audio is AES-encrypted IMA-ADPCM; see [A note on audio](#a-note-on-audio).
³ V380 cameras are always reached through V380's cloud relay, so an internet connection is needed even at home.
⁴ Needs a camera password (the iCSee cloud refuses cameras without one) and the camera's serial number,
read automatically on Save. Remote video uses the SD stream.
⁵ Built from V380 Pro's own code (it adds cameras found on Wi-Fi as `admin` with an empty password), but
not yet tested on a V380 camera that has no password. Leave the password empty and Save: if the camera
accepts that, OpenV380 offers to set one. A camera that isn't on Wi-Fi yet still needs V380 Pro to set up.

## Features

- ✅ **Live view** in a floating, always-on-top window — one click on the menu-bar icon, or the global shortcut **⌃⌥V**
- ✅ **Multiple cameras**: add as many as you like, switch with tabs (or keys **1–9**), and watch them all in the **All** grid (key **0**). Double-click a tile to open that camera (no reconnect: the stream keeps running)
- ✅ **Arrange the grid**: **drag a tile onto another to reorder** (or drag cameras in Settings' list); **hide a camera** with the eye button on its tile (e.g. while it's unplugged) and bring it back from the eye menu in the grid's corner
- ✅ **Detect Cameras**: finds V380 and iCSee / XMEye cameras on your Wi-Fi and fills in their details
- ✅ **SD-card recordings** — a 24-hour timeline (motion / alarm / normal, colour-coded), clip list, and seek
- ✅ **Fast playback** — **1×–32×** (16×/32× scan by keyframes)
- ✅ **Download a clip** as a standard **.mp4** — 15s / 30s / 1m / 5m, a **custom length** (decimals like 2.5 min), or to the end. No re-encoding, so it's fast and lossless
- ✅ **Bulk download a date range** — every recording across the dates you pick, saved as individual `.mp4` files into a folder (resumable — it skips files already downloaded)
- ✅ **Digital zoom & pan** on live, grid and recordings: pinch or scroll to zoom (toward the cursor), two-finger double-tap for 2×, drag to pan, double-click to reset
- ✅ **Windows remember their place**: the live view, camera grid, recordings and Settings each reopen where you left them
- ✅ **PTZ** (pan/tilt) via a press-and-hold d-pad, for cameras with motors
- ✅ **Camera light** (white LED / floodlight) toggle
- ✅ **Live audio** with mute / unmute (off by default; **M**). Only a single camera's view plays sound; the All grid is silent
- ✅ **Talk through the camera** — two-way audio like V380 Pro's talk button: click the mic (or press **T**) and your Mac's microphone plays on the camera's speaker
- ✅ **Works from anywhere**: V380 through V380's cloud with just your Device ID + password; iCSee through the iCSee cloud by serial number (P2P or relay). No RTSP/ONVIF setup, no port forwarding, no account
- ✅ **Password setup for iCSee**: cameras that ship without a password get a popup to set one (needed for remote access)
- ✅ **iPhone & iPad app** from the same code, for personal installs: live, grid, recordings and settings, plus an Android-style **pattern lock** (see [iPhone & iPad app](#iphone--ipad-app))
- ✅ **Private by design** — credentials stay in the macOS Keychain; video streams to memory and is never written to disk (except clips you explicitly export)

Roadmap:

- ⬜ V380 SD stream on cameras that encrypt it with an unknown key (they use HD for now)

## iPhone & iPad app

A native iOS app (iOS 17+) in [`iOS/`](iOS), sharing the camera code and most of the app logic
with the Mac app. It's meant for **personal installs from Xcode** (no App Store).

- **Live view:** camera chips (All plus each camera), pinch to zoom toward your fingers, drag to pan
  while zoomed, double-tap for 2×, the LOCAL / REMOTE badge, mute, light, a hold-to-move PTZ pad,
  hold to talk, and HD / SD.
- **All grid:** every camera at once (two columns in landscape); tap a tile to open it.
- **Recordings:** day navigation, the 24-hour timeline, the recording list, playback with ±10 s and
  1×–32× speed, and a video pane you can drag taller.
- **Settings:** the same camera form as the Mac (Detect Cameras, iCSee remote access and password
  setup, V380 password change), reordering, and a **Connection Log** to see why a camera won't
  connect.
- **App Lock:** an Android-style **4×4 unlock pattern** at launch and when you come back to the app
  (immediately, or after 1 or 5 minutes). Face ID or your passcode is the fallback if you forget it.
  The pattern is stored only as a salted hash in the iPhone's Keychain.

The phone has its own Keychain, so add your cameras again on it (**Detect Cameras** helps). V380
cameras might not show up in Detect on iPhone (iOS limits broadcast searches); type the Device ID
instead.

### Install on your own iPhone

You need Xcode and an Apple ID. A paid developer account makes installs last a year (free accounts
need a re-install every 7 days).

```sh
brew install xcodegen
cd iOS
cp Signing.xcconfig.example Signing.xcconfig   # put your team ID in it (kept out of git)
xcodegen                                       # generates OpenV380iOS.xcodeproj
open OpenV380iOS.xcodeproj                     # pick your iPhone, then Run
```

Turn on **Developer Mode** on the iPhone (Settings → Privacy & Security) the first time. Builds
installed this way don't expire after 90 days like TestFlight builds; they last as long as your
development certificate and provisioning profile (up to a year), and a re-install renews them.

## Download

Grab `OpenV380.app` from the [Releases](../../releases) page, or build from source below.
The release build is ad-hoc signed (not notarized), so on first launch **right-click the
app → Open** to get past Gatekeeper. It contains no credentials — those live only in your
Keychain, entered on first run.

## Requirements

- macOS 13 or later (Apple Silicon or Intel)
- Swift toolchain (Xcode command-line tools) to build
- **V380:** your camera's **Device ID** and **device password** (shown in the V380 Pro app under
  the camera's name; this is the camera's own password, **not** your V380 account password).
  On the same Wi-Fi, **Detect Cameras** in Settings fills in the Device ID for you.
- **iCSee / XMEye:** the camera's IP address on your network (see [iCSee cameras](#icsee-cameras))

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

Newer V380 cameras send audio (frame type `0x16` live, `22` in recordings) as a 16-byte header
plus a 256-byte block encrypted with AES-ECB using the session's media key (the same key as the
video). Decrypted, each block is self-contained IMA-ADPCM: an int16 starting sample, the step
index, a zero byte, then 252 bytes of 4-bit samples, **low nibble first**, giving 504 samples at
8 kHz. Each block's end state matches the next block's header, which is how the nibble order
was confirmed. Older cameras' A-law and continuous-ADPCM audio still work. OpenV380 stays
silent (rather than playing static) if a stream's audio can't be decoded. Recordings made
while the camera heard nothing decrypt to plain silence.

## iCSee cameras

iCSee / XMEye cameras (Xiongmai firmware, set up with the **iCSee** phone app) work on your
local network, and with **Remote access** on, from anywhere through the iCSee cloud.

### 1. Find the camera's IP address

Do this once, on the same Wi-Fi as the camera. The easy way: press **Detect Cameras** at the top
of the camera form. OpenV380 searches the network and lists the cameras it finds, V380 ones too;
click one to fill in its type and address. Cameras that answer Xiongmai's search also give their
serial number, which saves a step for remote access.

Otherwise, look it up:

- In the **iCSee app**: open the camera → ⚙︎ settings → network / device info.
- Or in your **router's** list of connected devices.

Give the camera a **fixed IP** in your router (a DHCP reservation), so the address doesn't change.

### 2. Add it in OpenV380

**Settings → Cameras → Add Camera**, then:

| Field | What to enter |
|---|---|
| Camera type | **iCSee / XMEye** |
| Name | Anything, e.g. "Living room" |
| IP address | From step 1 (or press **Detect Cameras**), e.g. `192.168.1.50` |
| Port | `34567` (leave the default) |
| Username | Usually `admin` |
| Device password | The **camera's** password, *not* your iCSee account password. Often empty on a new camera. |
| Serial number | Leave empty: it's read from the camera on Save (or filled in by **Detect Cameras**). Type it only to add a camera remotely (see step 3). |
| Remote access (away from home) | On by default, to watch from anywhere (see step 3). Turn off for local-only. |

Press **Test** to check the login. With Remote access on, it checks both routes, e.g.
"Local: OK · Remote: OK". Then press **Add** / **Save**.

### 3. Remote access

With **Remote access** on, OpenV380 connects through the iCSee cloud first, using the camera's
serial number, and falls back to the IP address if the cloud can't be reached. With it off, only
the IP address is used.

- **Save once at home.** On Save, OpenV380 reads the serial number from the camera over your
  network. After that it works from anywhere.
- **Or add it remotely, without an IP address:** leave the IP empty, turn on Remote access, and enter
  the **serial number** (iCSee app → the camera → device info) and the camera's password.
- **The camera needs a password.** The iCSee cloud refuses remote logins to cameras that have none
  (see step 4).
- **Badge:** the live view and grid show **LOCAL** (red) or **REMOTE** (green), so you know which
  route is in use.
- **Quality:** remote video uses the SD stream (the cloud relay manages about 1 Mbit/s), and
  connecting takes about 10 s. On the local network you get full HD instantly.
- **Busy limit:** the camera allows only a few remote sessions at once, and a closed one lingers for
  about 35 s. If you reconnect many times in a row, it may refuse for a minute.

### 4. Cameras without a password

Many iCSee cameras ship with an **empty password**. When you save a camera with an empty password,
OpenV380 checks whether the camera really has none, and if so shows a **"This camera has no
password"** popup:

- Type a password twice, or press **Generate Strong Password** (and **Copy** it somewhere safe).
- **Set Password** changes it on the camera over your network and saves the camera with it.
- The **iCSee phone app** will ask for the new password once; enter the same one there.
- With Remote access **on**, a password is required. With it off, you can choose **Not Now**,
  though anyone on your network can then watch and control the camera.

If the camera *does* have a password and you left the field empty, OpenV380 tells you to enter it.

### How cameras are identified

An iCSee camera is identified by its **serial number**, not its IP address: an address can pass to
another camera (your router's DHCP, or a camera swapped for a new one). So you can add a new camera
at an address an old one used, and if a saved camera's address now answers with a different serial,
OpenV380 won't show that other camera. With Remote access on, it uses the cloud instead.

### What works

Live view (H.264/H.265, HD/SD), audio, two-way talk, PTZ, the white light, SD-card recordings,
playback with seeking, and clip/bulk downloads. This works on the local network and remotely.

### How it works

iCSee cameras speak Xiongmai's **DVRIP / Sofia** protocol on TCP `34567`: a 20-byte header followed
by JSON commands, with MD5-based "Sofia" password hashing. Live video (`OPMonitor`), PTZ
(`OPPTZControl`), the white light (`Camera.WhiteLight` config), two-way audio (`OPTalk`, G.711
A-law), SD-card listing (`OPFileQuery`) and playback/download (`OPPlayBack`) are implemented
natively. Layouts follow [OpenIPC/python-dvr](https://github.com/OpenIPC/python-dvr) and
[go2rtc's dvrip package](https://github.com/AlexxIT/go2rtc/tree/master/pkg/dvrip).

Remote access uses Xiongmai's **XMCloud** NAT service, all over UDP:
1. `secu100.net:7999` names a master server, and the master (port 8777) says which NAT server the
   serial number is registered with.
2. A PeerConnect through that NAT server returns the camera's addresses and a relay.
3. OpenV380 tries a direct P2P path and the relay at the same time.
4. **XMIP** (sequence numbers, ACKs and retransmits) turns UDP into a reliable stream, and the same
   DVRIP protocol runs on top.

The packet formats come from
[ramazansancar/xmeye-wrapper](https://github.com/ramazansancar/xmeye-wrapper) and were verified
against a real camera.

### Command-line testing

```sh
swift build
U=admin; IP=192.168.1.50
.build/debug/v380probe --discover                              # find cameras on the network
.build/debug/v380probe --icsee $IP $U '' 10 live.h264          # live → file ('' = empty password)
.build/debug/v380probe --icsee $IP $U @~/cam-pass.txt 10 live.h264  # @file: password read from a file
.build/debug/v380probe --icsee $IP $U '' --list 2026-11-27     # SD-card recordings
.build/debug/v380probe --icsee $IP $U '' --play 2026-11-27 --seek 60   # play from 60 s into a recording
.build/debug/v380probe --icsee $IP $U '' --talk                # chime on the speaker
.build/debug/v380probe --icsee $IP $U '' 5 x.h264 --ptz left   # pan for 1 s
.build/debug/v380probe --icsee $IP $U '' --light on
.build/debug/v380probe --icsee $IP $U @~/cam-pass.txt 30 r.h264 --remote    # cloud only (serial read over LAN)
.build/debug/v380probe --icsee $IP $U @~/cam-pass.txt 30 r.h264 --fallback  # simulate being away from home
```

## FAQ

**Is there a V380 Pro app for Mac?**
Not an official one; V380 Pro is a phone app. OpenV380 is a native macOS app that connects to the
same cameras with the same Device ID and password, through V380's cloud, so it works from anywhere.

**How do I watch an iCSee or XMEye camera on a Mac?**
Add it in OpenV380 as **iCSee / XMEye** with its IP address. Turn on **Remote access** to watch it
away from home through the iCSee cloud. See [iCSee cameras](#icsee-cameras).

**Can I watch the camera without the phone app?**
Yes. Once it's set up with the phone app (Wi-Fi pairing), OpenV380 needs only the camera's login.

**Can I download SD-card recordings to my Mac?**
Yes. Save a clip or a whole date range as standard `.mp4` files without re-encoding.

**Does it need RTSP, ONVIF, port forwarding or a VPN?**
No. V380 cameras go through V380's cloud, and iCSee cameras through the iCSee cloud (or directly
on your network).

**Is it free? Does it collect data?**
It's free and MIT-licensed. Logins stay in your Mac's Keychain, and it has no analytics or
accounts of its own.

**Which cameras work?**
Cameras managed with the **V380 / V380 Pro** app (Macrovideo), and cameras managed with **iCSee**
or **XMEye** (Xiongmai firmware, DVRIP on port 34567). Many brands sell these under their own
names: if the phone app is V380 Pro, iCSee or XMEye, it should work.

## Troubleshooting

**iCSee remote: "refuses remote logins without a password"**: the camera has an empty password.
Edit the camera in Settings, clear the password field and Save; the "no password" popup lets you set one.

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
