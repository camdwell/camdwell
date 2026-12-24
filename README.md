# Camdwell

[![Tests](https://github.com/camdwell/camdwell/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/camdwell/camdwell/actions/workflows/tests.yml)
[![Latest release](https://img.shields.io/github/v/release/camdwell/camdwell?label=release)](https://github.com/camdwell/camdwell/releases/latest)
[![Licence: AGPL v3](https://img.shields.io/github/license/camdwell/camdwell?label=licence)](LICENSE)
[![Mac, Linux, Proxmox, iPhone, iPad](https://img.shields.io/badge/runs%20on-Mac%20%C2%B7%20Linux%20%C2%B7%20Proxmox%20%C2%B7%20iPhone%20%C2%B7%20iPad-0f6b5c)](#ways-to-run-it)
[![iPhone and iPad on the App Store](https://img.shields.io/badge/App%20Store-iPhone%20%C2%B7%20iPad-0d96f6?logo=apple)](https://apps.apple.com/app/id6840964698)
[![iPhone and iPad beta on TestFlight](https://img.shields.io/badge/TestFlight-join%20the%20beta-0d96f6?logo=apple)](https://testflight.apple.com/join/R3EPhBHa)
[![Guide](https://img.shields.io/badge/guide-wiki-555)](https://github.com/camdwell/camdwell/wiki)

Camdwell finds the cameras on your network and shows them all on one screen. It records them, lets you look
back through the day, and moves the cameras that can move. Your video stays on your own disk: there is no
account and no cloud.

![The Camdwell camera wall in a browser, with six cameras and the look-back timeline](docs/wall.jpg)

**Coming from Synology Surveillance Station?** Camdwell runs beside it on any Linux machine or Proxmox container,
with no licence per camera. It can play back Surveillance Station's existing recordings, and it accepts the same
webhooks, so a detector or automation that triggers Surveillance Station rules can trigger Camdwell too.

**Status: early-stage and actively developed.** The iPhone and iPad app is released on the App Store; the Mac app
and Linux server are also available as early releases. Work started on 28 November 2026, and Camdwell is built with
heavy AI help (see [How Camdwell is made](#how-camdwell-is-made)). It works on the author's cameras (Hikvision,
Uniview and generic ONVIF models) and runs beside Surveillance Station there, not instead of it. Expect rough edges,
especially with camera brands not yet tested.


## What it does

- **Finds cameras for you.** ONVIF discovery, UPnP, Bonjour and a sweep of the local network. You type one
  username and password and Camdwell tries it on the cameras it found, at most twice per camera.
- **Live wall.** Every camera on one screen, straight from the camera with no re-encoding.
- **Recording and look-back.** Records what the camera sends, keeps the number of days you choose, and never
  fills the disk to the last byte. A timeline lets you go back to any moment.
- **Full-quality recording (Linux server).** Optionally keeps the camera's best picture, with its sound, as
  ordinary video files in a folder you choose, which can be a network share. Off until you choose a folder.
  See [Full-quality recording](#full-quality-recording-linux-server).
- **Walls.** Put cameras on named walls (Home, Shop, Yard…) and switch between them. A camera can be marked
  view-only (a tick box in the web page; in the Mac app it is set in `cameras.json` for now): it is connected only
  while you look at it and is not recorded, which suits cameras that a recorder already keeps.
- **Snapshots and sharing.** Save or share the picture as it is now from the large view (Mac app, web page, iPhone);
  the iPhone app also saves a video of what is shown to Photos, exactly as the camera sent it.
- **Save a clip while looking back.** On the server's web page, Save clip gives up to an hour of full-quality
  footage as one file. In the Mac app (from version 0.5.17) and on iPhone and iPad (from version 1.0.20), mark Start
  Here and End Here while looking back, then Save Clip: the Mac saves an MP4 file where you choose, the iPhone and
  iPad save to Photos. A Camdwell server hands over its full-quality recording in moments, up to an hour. On iPhone
  and iPad, footage from a recorder is saved as it plays, up to ten minutes. From iPhone and iPad version 1.0.26 and
  Mac version 0.5.25, one touch or click makes a clip of 30 seconds, 1, 2, 5 or 10 minutes, and yellow handles under
  the timeline move its two ends.
- **From one camera to the next.** With a camera open large, move to the one before or after it on the wall: swipe
  sideways on iPhone and iPad, press the left and right arrow keys in the Mac app and on the web page. Past the last
  camera comes the first. (In the Mac app the timeline's ten-second steps take Shift while a camera is open.)
- **HD or SD, and what it costs.** Where a camera has a full-quality stream and a lighter one, the large view has
  HD and SD buttons, for the live picture and for recordings, and says what is playing: the stream, the size of its
  picture and how much data it uses, for example "HD · 2560×1440 · 5.8 Mbit/s". The choice is kept from one camera
  to the next. A stream that does not arrive gives way to the other, and the view says so.
- **Tiles your way.** Let Camdwell fit every camera on the screen, or choose how many sit side by side.
- **Monitor mode.** For a screen left showing your cameras: a spare iPad on a charger, a Mac behind a screen on the
  wall, or a browser on any tablet. After a few seconds without a touch the buttons go away until you touch the
  screen or move the pointer, the screen stays on, the walls can take turns by themselves and the picture can dim at
  night. On iPhone and iPad (from version 1.0.20) and in the Mac app (from version 0.5.17) it is in Settings; on the
  web page (from server 0.5.6) it is the Monitor button.
- **A floating camera.** A button in a camera's large view floats it in a small window over your other apps: picture
  in picture on iPhone and iPad (from version 1.0.20), a small window of its own in the Mac app (from version
  0.5.17), and the browser's floating window on the web page (from server 0.5.6, in browsers that have one). A
  floating camera stays connected until its window is closed.
- **Widgets.** A widget shows a camera's latest picture, its name and the time the picture was taken; touch or click
  it to open the camera. On the Home Screen of an iPhone or iPad (from version 1.0.20), and on the desktop or in
  Notification Centre on a Mac (from version 0.5.17). A widget is not live: it shows the picture from when Camdwell
  last showed that camera, and says how old it is. On iPhone and iPad a Lock Screen widget opens a camera and shows
  no picture.
- **Turn and zoom through a relay.** A camera shown through a relay or a recorder can be given its own address and
  login (right-click or long-press its tile, Turn and Zoom…), so its controls and saved views work in the Mac and
  iPhone apps.
- **Turn and zoom through a Hikvision recorder (Linux server).** A camera on a recorder's coax input is turned by
  the recorder itself: open the camera large in the web page and press "Add turn and zoom…". It uses the recorder
  login already saved for looking back.
- **Look back through a recorder (Mac and iPhone apps, early).** A camera that names its Hikvision or Uniview
  recorder can play that recorder's footage from a time you pick. The recorder's login is typed in once, by hand.
- **Turn and zoom** for cameras that support it, with their saved positions.
- **Sound** from cameras that send it (G.711 and AAC), live and in the recording. In the Mac and iPhone apps,
  live sound that falls behind the picture is let go to catch up, so what you hear stays close to what you see.
- **A sound enhancer** in the Mac and iPhone apps, and on the server's web page for cameras that send G.711
  sound, for camera microphones that are small and far from whoever is speaking. Five amounts, adjusted by ear while the camera plays: noise reduction, room echo, voice clarity,
  loudness and rumble cut. It works on live and recorded sound, and nothing leaves your device.
  [Hear it](https://camdwell.com/enhancer-demo.mp4): a test voice in a simulated noisy room, before and after.
- **Movement marked for you.** Each camera is checked about once a second; the moments something moved show on
  the timeline and in an Events list with a picture, so you do not have to search the recording.
- **Rules and detections from outside (Linux server).** Another program that spots people, vehicles or animals can
  mark them on a camera's timeline, with a picture, and Camdwell can tell another address about each one. The
  pictures are kept in a library of their own. See [Rules and snapshots](#rules-and-snapshots-linux-server).
- **People, vehicles and animals recognised** (optional). The Mac app uses macOS's own recognition for people, cats
  and dogs. The Linux server recognises people, vehicles, cats and dogs by itself, on the processor, where the
  picture moved (Settings, Movement and objects); the recognition library and model are downloaded and checked the
  first time. It can also ask an object-detection service you run yourself (any that answers the DeepStack
  request, such as CodeProject.AI Server).
- **Health warnings** when a camera drops out or sends video that will not play smoothly.

## Ways to run it

| | Mac app | Linux server |
|---|---|---|
| For | A Mac that is on when you want to watch | A small always-on machine or a Proxmox container |
| You use it through | The app | A web page, from any device on your network |
| Needs | macOS 14 or later, Apple silicon | Debian 13 or Ubuntu 24.04, or Docker; 64-bit Intel/AMD |

There is also an [iPhone and iPad app](#iphone-and-ipad), on the App Store.

More help is in the [wiki](https://github.com/camdwell/camdwell/wiki): camera settings, a
[disk calculator](https://camdwell.com/calculator.html) and troubleshooting.

### Linux

Download `camdwell-<version>-linux-x86_64.tar.gz` from the
[latest release](https://github.com/camdwell/camdwell/releases/latest). The Linux server has its own version number,
which the file name carries, so it can differ from the release's number. Then:

    tar xzf camdwell-*-linux-x86_64.tar.gz
    cd camdwell-*-linux-x86_64
    sudo sh install.sh

The installer also installs FFmpeg, which Camdwell uses to notice movement (everything else works without it),
and two small system libraries the server needs: libcurl and libargon2.

Open `http://<that machine>:8719` in a browser and choose a password. Camdwell runs as its own service
account (`camdwell`), keeps its files in `/var/lib/camdwell`, and starts at boot.

To record to another disk, mount it, then allow the service to write there:

    sudo systemctl edit camdwell      # add:  [Service]  ReadWritePaths=-/mnt/your-disk

and choose the folder under Settings in the web page.

### Full-quality recording (Linux server)

The recording described above keeps the smaller stream that the wall shows. Full-quality recording keeps each
chosen camera's best stream instead, with its sound, as ordinary MP4 files that any video player opens. It is
off until you choose a folder, and it costs a second connection to each camera you choose. A view-only camera
that you tick here is still recorded in full quality: view-only applies to the smaller recording.

To switch it on: connect the disk or share, open Settings in the web page, find Full-quality recording, type the
folder's full path (for example `/mnt/recordings`), choose Use this folder, then tick the cameras to keep. A
new folder must exist and the service must be allowed to write in it; the page tells you how if it is not.

**Looking back.** The timeline shows a thin band where full-quality footage exists, and it reaches back that far
even when the smaller recording is off. Footage from the smaller recording plays when it has the moment.
Full-quality footage plays when the smaller recording does not hold the moment, or when you ask for it.

**Saving a clip.** When you are looking back, choose a camera and a length, then Save clip. You get one MP4
file with the pictures and the camera's sound exactly as recorded. A clip can be up to an hour long through the
web address; the button offers 1, 5 and 15 minutes, and is hidden on narrow screens.

The settings, limits, web addresses and known limits are in [RECORDING-AND-RULES.md](RECORDING-AND-RULES.md).

### Rules and snapshots (Linux server)

A rule says: when this address is called, mark this camera with this label (person, vehicle, cat, dog…). Add rules
under Settings, Detections from outside. Each rule has its own secret address to give to the program that does the
spotting. A rule can keep a picture, can follow a weekly schedule, and can tell another address (Home Assistant, n8n)
each time it fires.

The pictures that rules make are copied into a snapshot library, kept for 30 days and up to 2 GB unless you
change that under Settings, Snapshots. The newest are shown there; Show more lists older ones. Details are in
[RECORDING-AND-RULES.md](RECORDING-AND-RULES.md).

### Proxmox

Run this in the Proxmox VE host's shell. It creates a small Debian 13 container (2 cores, 2 GB memory, 8 GB
disk) with Camdwell running in it, and prints the address to open:

    bash -c "$(curl -fsSL https://raw.githubusercontent.com/camdwell/camdwell/main/proxmox/ct/camdwell.sh)"

The script uses the Proxmox VE community-scripts build engine but lives in this repository; Camdwell is not
listed on the community-scripts site.

### Docker, and Synology Container Manager

The Linux server is also an image, `ghcr.io/camdwell/camdwell` (64-bit Intel/AMD). Use the host's network, so that
Camdwell can find your cameras (discovery uses multicast, which a container's own network does not pass on):

    mkdir -p camdwell && sudo chown 8719:8719 camdwell
    docker run -d --name camdwell --restart unless-stopped --network host \
      -e TZ=Europe/London -v "$PWD/camdwell":/var/lib/camdwell ghcr.io/camdwell/camdwell:latest

The first line makes the folder for your settings and gives it to the user the server runs as inside the image
(number 8719, not root): the server must be able to write there. Or use [packaging/docker/compose.yaml](packaging/docker/compose.yaml). On a Synology NAS: Container Manager, Project,
Create, paste the compose file and change the folders to ones on your volume (for example `/volume1/docker/camdwell`);
if the server cannot write there, give user number 8719 the right to. Then open `http://<that machine>:8719` and choose a password. For full-quality recording, mount another folder or
share into the container and choose it under Settings.

Recording many cameras, and recognition in particular, is real work: on a small NAS start with a few cameras and
watch its load. Models with an ARM processor cannot run the image yet.

### Mac

Download the disk image from the [latest release](https://github.com/camdwell/camdwell/releases/latest), open it and
drag Camdwell to Applications. The first time it runs, macOS asks to let it find devices on your local network: choose Allow.

Version 0.5.19 adds to looking back. The timeline can show the whole stretch, five minutes or one minute around the
picture, with skips to match, and a recording can be paused with the space bar. A recording kept by a Camdwell
server also plays at a quarter of the speed up to four times, and one picture at a time with the `,` and `.` keys.
The Events window lists a paired Camdwell server's events beside the Mac's own. When a recorder cannot be reached,
playback carries on through your paired Camdwell server, and a recording is paused when the screen locks.

Version 0.5.25 makes saving a clip easier. Click a length, from 30 seconds to 10 minutes, to make a clip that starts at
the moment on screen, then drag its yellow handles to move either end. The timeline can also show ten minutes, and the
closer views are drawn larger with the times written underneath. Clips on the Mac are saved from a Camdwell server's
full-quality recordings.

### iPhone and iPad

The iPhone and iPad app is on the [App Store](https://apps.apple.com/app/id6840964698). Test versions are offered
in a public beta, through Apple's TestFlight; the beta also works where the App Store does not list Camdwell yet. To join
it, install Apple's TestFlight app, then open this link on the device or point its camera at the code:

**[testflight.apple.com/join/R3EPhBHa](https://testflight.apple.com/join/R3EPhBHa)**

<a href="https://testflight.apple.com/join/R3EPhBHa"><img src="docs/testflight-qr.png" width="160" alt="QR code for the Camdwell TestFlight beta"></a>

It needs iOS or iPadOS 17 or later. The app finds cameras and signs in, shows walls and a large view with sound and
a sound enhancer, pinch zoom, a sideways swipe to the next camera, a choice of HD or SD with the data rate shown,
turn and zoom and looking back through a recorder, and can bring in the camera list from the Mac app (File > Export
Camera List). It is free for up to four cameras; Camdwell Plus is a single purchase that shows as many as you have. It does
not record: it plays what a Camdwell server or a recorder kept.

Version 1.0.21 added one-minute and five-minute views of the timeline, 10-second skips, and playback that carries on
through your paired Camdwell server if the connection to a recorder fails; a clip saved that way keeps the camera's
sound. Version 1.0.20 added monitor mode for a device left showing your cameras, saving a clip while looking back,
picture in picture, and Home Screen and Lock Screen widgets. A Home Screen widget keeps the latest picture of its
camera on the device, for that widget only.

Version 1.0.23 adds, for recordings kept by a Camdwell server, playback at a quarter of the speed up to four times,
and steps of one picture at a time; a Recent Events screen that lists the movement the server recorded; and cameras
that stop playing when the device locks.

Version 1.0.26 makes saving a clip easier. Touch a length, from 30 seconds to 10 minutes, to make a clip that starts at
the moment you are watching, then drag its yellow handles to move either end. The timeline can also be enlarged to ten
minutes, with the times written under it.

The source is in the `iOS` folder; see Building from source.

**Away from home.** If you run the Linux server and have given it a web address (your own domain, a Cloudflare
tunnel), the app can watch through it: Settings, Camdwell Server, the address and the server's password. The server's
cameras appear on walls named Remote, with live video, sound, look-back and turn and zoom, from anywhere the address
can be reached. If Cloudflare Access stands in front of the address, make a service token for the app and paste it on
the same screen.

If the tunnel or proxy runs on another machine (or on the same one), tell the server its address, so that each visitor's
wrong passwords count against that visitor alone: `sudo systemctl edit camdwell`, add `[Service]` and
`Environment=CAMDWELL_TRUSTED_PROXIES=192.168.1.20` (the proxy's address; `127.0.0.1` for the same machine),
`Environment=CAMDWELL_REQUIRE_HTTPS=1`, then `sudo systemctl restart camdwell`. This setting makes Camdwell reject
requests unless they arrive from that trusted proxy with `X-Forwarded-Proto: https`; configure the proxy to terminate
TLS and overwrite both forwarded headers. The proxy must add `X-Forwarded-For` (a Cloudflare tunnel does; nginx does with
`proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`). Name only a proxy
you run: the server believes what it says about who is asking and whether the original request used HTTPS. The
service does not provide TLS itself. Do not expose its HTTP port to the public internet. Health and still-picture
keys support `Authorization: Bearer …`; their copied addresses now omit the secret. Prefer the bearer header for
health and still-picture requests, and configure your proxy to redact query strings from access logs because legacy
health, still-picture, and webhook URLs can contain tokens. A browser where you have signed in with the
owner's password is remembered (the Mac app from 0.5.13 and the iPhone and iPad app from 1.0.15 do this too), and
still gets in quickly while strangers are guessing.

**Recorders through the server.** The server can take a camera list from the apps (`POST /api/import-list`) and a
recorder's login (`POST /api/recorder-login` with `host`, `user`, `password`). A view-only camera that names its
recorder can then be looked back through from the app, wherever you are. When the recorder is on a network the server
cannot reach but a go2rtc relay that carries its cameras can, the server asks the relay to fetch the footage.

## Building from source

    swift build -c release            # the server (camdwell) and the test tool (camdwell-scan)
    swift test
    cd App && xcodegen generate       # the Mac app; then build the Camdwell scheme in Xcode
    cd iOS && xcodegen generate       # the iPhone and iPad app; open CamdwellIOS.xcodeproj in Xcode

Everything is written in Swift. The only third-party code in the repository is the C header of ONNX Runtime
(`Sources/COrt`, with its licence notice), which the server's recognition talks to; the library itself is downloaded
when recognition is switched on. On Linux, movement detection runs FFmpeg as a separate program when it is installed.
`Sources/CamKit` is the shared engine (discovery, ONVIF, RTSP, recording), `Sources/CamDetect` the recognition,
`Sources/camdwell` the Linux server and its web page, `App/` the Mac app, `iOS/` the iPhone and iPad app.

## How Camdwell is made

Camdwell is written almost entirely by an AI coding assistant (Claude Code, from Anthropic), directed by one
person. Saying so plainly lets you weigh it.

**What the AI does:** writes the code, the automated tests, this README, the wiki and the website; reviews its own
changes in separate review passes; builds and packages releases.

**What I do:** decide what Camdwell should do and how it should behave, try every change on real cameras at home,
judge the picture and sound myself, and decide when something is ready. Nothing is published or released without my
go-ahead. I do not read the code line by line.

**How it is checked:**
- More than 300 automated tests, plus a fake camera for the tricky network cases.
- A separate AI review of each larger change, including a security pass.
- Real use: it has recorded 12 cameras at home around the clock since early December 2026, beside Surveillance
  Station, and a daily script compares the two and flags any gap over 10 seconds that Surveillance Station
  covered and Camdwell missed.

**What that means for you:** it is young software for a job where reliability matters. Run it beside your
current recorder until it has earned your trust, and do not expose it to the internet without a tunnel or VPN.
Problem reports and code reviews from people who read Swift are very welcome.

| Area           | AI involvement |
|----------------|----------------|
| Design         | Pair: I set the goals and behaviour, the AI proposes how |
| Implementation | Generated |
| Testing        | Automated tests generated; real-camera testing paired |
| Documentation  | Generated, checked by me |
| Review         | Generated (separate AI review passes) |
| Deployment     | Assisted: the AI builds and releases, only when I say so |

## Helping

The most useful help is telling us how your camera behaves: see [CONTRIBUTING.md](CONTRIBUTING.md). Security
problems go through the [security policy](SECURITY.md).

## Privacy

Camdwell talks to your cameras and your own servers, and sends no usage data. The only other connections are
downloads you start by switching something on: the recognition library and model (from Microsoft's NuGet service and
GitHub, checked by fingerprint) when you turn on recognition on the server, and Cloudflare's connector when you choose a
Cloudflare tunnel in the Mac app. Remote viewing is off unless you turn it on. See the
[privacy page](https://camdwell.com/privacy.html).
