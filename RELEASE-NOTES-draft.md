# Camdwell server NEXT (draft)

This is a draft for the next server release. The version number is not chosen yet. Nothing here has been
released.

## In short

- Full-quality recording: keep each chosen camera's best picture and sound as ordinary MP4 files, in a folder you
  choose.
- Look back in full quality, see where that footage exists, and save any stretch of it, up to an hour, as a clip.
- Rules and detections from outside: another program can mark people, vehicles and animals on the timeline, with
  a picture.
- A snapshot library keeps those pictures for as long as you choose.
- Mac and iPhone apps: live sound stays close behind the picture.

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
- `GET /api/footage` says where full-quality footage exists. The page draws it as a thin band under the
  timeline, and the timeline reaches back to the oldest of it, even when the smaller recording is off.
- `GET /export/<id>.mp4?from=&to=` gives a stretch of up to an hour as one MP4 file, with the pictures and the
  camera's sound exactly as recorded. In the page, Save clip appears while you look back (it is hidden on narrow
  screens).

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

### Mac and iPhone apps

- Live sound that has fallen behind the picture is let go to catch up, so what you hear stays close to what you
  see. Recorded footage is not affected. This comes with the next Mac and iPhone app builds, not the server.

### Also in this version

These are smaller changes made since the last release. Check each before publishing.

- A picture decoder that sticks is stopped after fifteen seconds, so that whatever waits for the picture is not
  held up for ever.
- The recording's free-space guard measures the disk afresh each time, and trusts the smaller of two figures.
- The recorder has a writing queue of its own for each camera, and counts and shows every failed save.
- Look-back through the recordings of a Synology Surveillance Station, and through a recorder's folder found
  by a relay camera's name, with sound.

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
  that is mounted only after Camdwell has started needs the service restarted. If you upgraded from an earlier
  version, the service file is not replaced for you: the older line, without the `-`, still works, but the
  service will not start while the folder is missing.
- **Cameras and connections.** Full-quality recording opens a second connection to each chosen camera. Some
  cameras allow only a few at once. Choose a few cameras first.
- **Disk space.** Main streams are much larger than the smaller ones. Use the
  [disk calculator](https://camdwell.com/calculator.html) and set days (and a size per camera if you want one).
- **Rule addresses are secrets.** The token is in the address and may appear in the logs of a proxy between the
  detector and Camdwell. Use **New address** if one leaks.
- **The detection address needs no sign-in.** The token is the only key. If Camdwell is reachable from the internet,
  allow that address only from the machine that runs the detector.
- **Downgrading.** The settings that this version adds are ignored by older versions. The full-quality files are
  ordinary MP4 files and stay where they are.
- **Looking back in full quality has sound in the page**, also for moments the ordinary recording no longer holds.
