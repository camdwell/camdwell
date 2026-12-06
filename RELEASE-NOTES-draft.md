# Camdwell 0.5.12: Linux server 0.5.2 and Mac app 0.5.12 (ready, not yet released)

The full notes for release 0.5.12. The short version is the GitHub release text. Nothing here is released until
that release is published.

## In short

- Full-quality recording: keep each chosen camera's best picture and sound as ordinary MP4 files, in a folder you
  choose.
- Look back in full quality, see where that footage exists, and save any stretch of it, up to an hour, as a clip.
- Rules and detections from outside: another program can mark people, vehicles and animals on the timeline, with
  a picture.
- A snapshot library keeps those pictures for as long as you choose.
- Mac and iPhone apps: live sound stays close behind the picture.
- Mac and iPhone apps and the web page: a sound enhancer for poor camera microphones. Apps: steadier live video on
  slow links.

The detail is in [RECORDING-AND-RULES.md](RECORDING-AND-RULES.md).

## What is new

### Full-quality recording

- Keeps each chosen camera's main stream, with its sound, as ordinary fragmented MP4 files that any player
  opens. One file for every ten minutes, in a folder for each camera and day.
- You choose the folder, which can be a network share, and the cameras. Settings has days to keep for all
  cameras and for each camera. A size limit per camera (in GB) can be set through `POST /api/full`.
- It never takes the disk down to its last bytes: it keeps free space of 5 GB or a twentieth of the disk,
  whichever is more, and deletes the oldest video first when the disk runs low.
- A marker file in the folder tells Camdwell that the folder is the right one. If a folder that was used
  before has lost its marker, because a share is not connected, Camdwell writes nothing anywhere and says so
  in Settings. It warns when the folder is on the server's own disk, which usually means a share that is not
  connected.
- Settings shows each camera's state, the files and space it holds, and any pictures let go because the disk was
  slow or saves the disk refused.
- The recorder learns how fast each camera's clock really runs, so that pictures and sound stay together.

### Looking back and saving clips

- Full-quality footage is played when you ask for it (`/play/<id>.mp4?t=&q=full`) and when the smaller
  recording does not hold the moment.
- `GET /api/footage` says where footage exists, full-quality and smaller recording. The page draws it as a thin
  band under the timeline, and the timeline reaches back to the oldest full-quality footage (up to 400 days),
  even when the smaller recording is off.
- `GET /export/<id>.mp4?from=&to=` gives a stretch of up to an hour as one MP4 file, with the pictures and the
  camera's sound exactly as recorded. In the page, Save clip appears while you look back (it is hidden on narrow
  screens).

### People, vehicles and animals recognised by the server

- Switch it on in Settings, under Movement and objects, for all cameras or chosen ones. Camdwell looks only where
  the picture moved, at that part's own size, and needs three looks to agree before it says anything. Things that
  stand still (a parked car) are remembered and not announced again until they move. What it finds is marked on
  the timeline as Camdwell's own, apart from detections that come from outside.
- It runs on the processor and never takes more than half of one core. The recognition library (ONNX Runtime
  1.31.1) and the model are downloaded the first time and checked against fixed fingerprints. Settings names the
  model in use.
- The usual model is YOLOX-Tiny. `CAMDWELL_DETECT_MODEL=yolox-s` in the service's environment chooses YOLOX-S
  for a wide picture, which finds more small and parked vehicles and costs about twice the time per look.
- Recognition is weakest at night.

### A picture of each camera as it is now

- `/still/<camera>.jpg` gives the latest picture of a camera. Signed in, it just works; for another system such
  as Home Assistant, make a key in Settings and add it to the address.

### Safer on the network

- A request whose head takes more than 10 seconds, or whose body takes more than 20, is cut off, and one address
  can have at most 24 unfinished requests.
- Sign-in attempts are counted before the password is checked. Many wrong passwords slow further attempts down
  (3 seconds each) instead of locking the account, so nobody can lock you out.
- A browser where the owner has signed in is remembered (a cookie that opens nothing by itself; the Mac and iPhone apps from their next builds). Its sign-ins
  have a lane of their own, which strangers' guesses cannot fill or slow down, and its wrong passwords are counted
  apart from everyone else's at the same address. Changing the password forgets every such device.
- Behind a Cloudflare tunnel or another proxy, name the proxy's address in `CAMDWELL_TRUSTED_PROXIES` and each
  visitor's wrong passwords count against that visitor alone, not against everyone who comes through the proxy.
  The proxy must add `X-Forwarded-For` (a Cloudflare tunnel does). Without it, everyone behind the proxy shares one count, as before.
- The watching password no longer wipes the count of wrong guesses at the owner's password, and a sign-in refused as
  too busy does not use up a try.
- Camera and detector addresses with control characters are refused, ONVIF values are escaped, a relay must be on
  a private network address, and the page carries a content security policy.

### Rules and detections from outside

- A rule is a camera and a label. A program that spots things calls the rule's secret address, in the same form
  Surveillance Station uses, and the moment becomes an event on the timeline with a picture.
- A rule can follow a weekly schedule (in the server's time zone) and can tell another address, such as Home
  Assistant or n8n, about each event it makes.
- Rules are made in Settings, Detections from outside, and through `/api/hooks`. Schedules can be set only
  through `/api/hooks` for now.

### Snapshot library

- A copy of each picture a rule makes is kept for 30 days and up to 2 GB, unless you change it in Settings,
  Snapshots. The newest are listed there, and Show more lists older ones.
- `GET /api/snapshots` lists them and `GET /snapshot/<id>.jpg` serves one.

### One camera, large: the next camera, and HD or SD

- With a camera open large, the left and right arrow keys (web page and Mac app) or a sideways swipe (iPhone and
  iPad) move to the camera before or after it on the wall. Past the last comes the first. The web page and the Mac
  app also have two small buttons for it. In the Mac app the timeline's ten-second steps take Shift while a camera
  is open, because the plain arrows now change camera.
- The large view has HD and SD buttons where a camera has two streams, for the live picture and for recordings,
  and a line that says what is playing, such as "HD · 2560×1440 · 5.8 Mbit/s". The choice is kept from one camera
  to the next. Until it is first made, things are as before: the web page and cameras that come through a server
  show the lighter stream, and cameras a device reaches itself show the full-quality one.
- On the server, HD for a live camera is a connection of its own to the camera for as long as someone watches.
  Recordings play in full quality when asked, where full-quality footage exists. A recorder that keeps no lighter
  footage plays its full-quality footage, and a full-quality stream that does not arrive gives way to the lighter.
- A camera on a Hikvision recorder's coax input can be turned and zoomed through the recorder: "Add turn and
  zoom…" under the camera in the web page.

### Mac and iPhone apps

- **Sound enhancer.** Camera microphones are small, far from whoever is speaking, and they hiss. With a camera open
  large and its sound on, Enhance (Mac: the Enhance button, or E, with the sliders button beside it; iPhone and
  iPad: the waveform button beside the speaker) cleans the sound up. Five amounts are adjusted by ear while the
  camera plays: Noise Reduction (hiss, hum, fans), Room Echo (the ring of the room that makes a voice hollow),
  Voice Clarity, Loudness (quiet sound up, loud sound held back) and Rumble Cut. There is one usual setting for
  every camera on that device, and a camera can have amounts of its own: move a slider while that camera is open.
  Use the Usual gives a camera back the usual amounts, and Make These the Usual gives its amounts to every camera
  without its own. The Enhance switch is each camera's own as well: switching it on for one camera leaves the
  others as they were. It works on live and recorded sound and on videos saved on the iPhone, adds about a thirtieth
  of a second of delay, and is done on your device. It starts switched off. Too much Noise Reduction muffles
  voices and chops the background: start low.
- **Sound enhancer in the web page.** The large view in the page has the same Enhance button and the same five
  amounts, kept in that browser, for every camera or for one. Here the server cleans the sound before sending it
  (`/audio/<id>.pcm?enh=noise,echo,voice,loudness,rumble`, each 0 to 100). It works for cameras that send
  telephone-style sound (G.711), which is most of them. For a camera that sends AAC sound the page plays it as
  the camera sent it.
- **A camera that is full.** Many cameras serve only a few viewers at once. When a camera refuses another viewer,
  Camdwell now says so ("This camera has no room for another viewer") instead of showing a fault. On the Mac the
  large view keeps the wall's picture and sound, and Snapshot still works. On the iPhone and iPad the wall tile
  gives its place to the large view and takes it back afterwards.
- **Leaving a camera properly.** The apps and the server now tell a camera when they stop watching, so that the
  camera frees the viewer's place at once instead of holding it until it notices. This cures a camera that
  played in SD but refused HD after the app had been opened and closed a few times.
- The iPhone app's demo camera has sound, so the enhancer can be tried without a camera.
- Mac: in a narrow window the large view's buttons show their pictures only, so that the line saying what is
  playing (such as "HD · 2560×1440 · 5.8 Mbit/s") is never cut short.
- **Steadier live video.** A live picture that arrives in bursts, as it does over a slow or busy link, is now shown
  at an even pace a fraction of a second behind, instead of stuttering. The wait grows only as far as the link
  needs and eases back when the link is steady.
- Live sound that has fallen behind the picture is let go to catch up, so what you hear stays close to what you
  see. Recorded footage is not affected. This comes with the next Mac and iPhone app builds, not the server.
- iPhone and iPad: with the picture zoomed in, the buttons above and below it now take their taps (the Back
  arrow did nothing before). In full screen a faint Back arrow stays when the other buttons are hidden.
- A login that a camera or server refused is not offered again by itself, because cameras lock an account after
  a few wrong passwords. On the iPhone and iPad it waits for Try Again or a changed login; on the Mac it is asked
  again after ten minutes and then every half hour.
- iPhone and iPad: the Face ID lock also covers a camera that was open, a paused recording can be saved as a
  snapshot, the app says when a recording has played to its end, a video being saved shows a REC mark on the
  picture, and wall tiles no longer ask a camera for sound nobody hears.
- iPhone and iPad, smaller things: a dot on each tile shows whether it is live, the wall chooser is always there,
  Find Cameras says why its button cannot be pressed and offers Open Settings when nothing was found, removing a
  recorder's login asks first, the timeline no longer jumps when a scroll starts on it, turn and zoom can be set
  up from the large view, and the opening picture is quicker after the first time.

### Also in this version

These are smaller changes made since the last release. Check each before publishing.

- When Camdwell makes a still picture with FFmpeg (for an event or a rule) and FFmpeg sticks, it is stopped after
  fifteen seconds, so that whatever waits for the picture is not held up for ever.
- The recording's free-space guard measures the disk afresh each time it checks. On the Mac it also trusts the
  smaller of two figures (the space the system calls available and the space really free). The Mac app 0.4.4
  already has this.
- The ordinary recording has a writing queue of its own for each camera, and counts and shows every failed save
  and every picture let go because the disk was slow.
- Look-back through the recordings of a Synology Surveillance Station, and through a recorder's folder found
  by a relay camera's name, with sound. The folder of Surveillance Station recordings is `/mnt/surveillance`
  unless another is set.
- Camera connections are more tolerant: a camera that hangs up is reconnected, Digest logins with SHA-256 work,
  a stale login nonce is answered again, and a camera that does not finish its opening exchange within 30 seconds
  is given up on. A placeholder maker name (such as NONE) is replaced by the brand the scan found, and unused
  preset slots are left out of a camera's preset list.
- On a phone-sized page the look-back controls no longer push the Live button off the screen.

## What changes for existing users

Nothing is switched on for you. After upgrading, a server that was working is working the same way:

- **Full-quality recording is off.** It starts only when you choose a folder and tick cameras. Until then Camdwell
  makes no second connection to any camera and writes nothing new.
- **No rules exist.** The detection address answers every call with "unknown token" until you add a rule.
- **The snapshot library is always present** with its defaults of 30 days and 2 GB, but stays empty until a rule
  with a picture fires. It lives in Camdwell's data folder (`/var/lib/camdwell/snapshots` on the Linux service).
- **The page asks for the footage map** whenever it draws the timeline. With full-quality recording off it gets
  an empty answer and looks as before.
- **The smaller recording is unchanged**: its folder, days and behaviour are as before.

## Upgrade notes

- **Using a disk or share for full-quality recording.** The service may write only to its own folder and to folders
  you allow. Run `sudo systemctl edit camdwell` and add `[Service]` and `ReadWritePaths=-/mnt/recordings` (your
  path), then `sudo systemctl restart camdwell`. The `-` lets the service start when the share is away. A share
  that is mounted only after Camdwell has started needs the service restarted. If you added the folder earlier without the `-`,
  it still works, but the service will not start while that folder is missing: add the `-`. Running `install.sh`
  again (the Linux download) replaces `/etc/systemd/system/camdwell.service` with the new one, and keeps what you
  added with `systemctl edit`. The Proxmox update replaces only the program, not the service file.
- **Cameras and connections.** Full-quality recording opens a second connection to each chosen camera. Some
  cameras allow only a few at once. Choose a few cameras first.
- **Disk space.** Main streams are much larger than the smaller ones. Use the
  [disk calculator](https://camdwell.com/calculator.html) and set days (and a size per camera if you want one).
- **Rule addresses are secrets.** The token is in the address and may appear in the logs of a proxy between the
  detector and Camdwell. Use **New address** if one leaks.
- **The detection address needs no sign-in.** The token is the only key. If Camdwell is reachable from the internet,
  allow that address only from the machine that runs the detector.
- **Downgrading.** An older version reads `settings.json` and ignores the settings this version added (the
  full-quality folder and cameras, the rules, the snapshot limits). It also writes the file afresh whenever it
  saves a setting, and what it did not know about is not written back, so those settings and the rules' secret
  addresses can be lost. Keep a copy of `settings.json` before you downgrade. The full-quality files are ordinary
  MP4 files and stay where they are.
- **Looking back in full quality has sound in the page**, also for moments the ordinary recording no longer holds.
