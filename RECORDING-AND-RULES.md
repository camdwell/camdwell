# Full-quality recording, rules and snapshots

This page covers three things in the Linux server and its web page: full-quality recording, rules with
detections from outside, and the snapshot library. It also covers live-sound catch-up in the Mac and iPhone apps.
For a short introduction, see the [README](README.md).

Every web address below needs you to be signed in, except the detection address in
[Rules](#rules-and-detections-from-outside), which works with a rule's secret token instead. (Outside this page, the
picture of a camera as it is now, `/still/<camera>.jpg`, and the health addresses `/api/health` and `/metrics` also
work with keys of their own, made in Settings.) In the examples,
`SERVER` is your server's address with its port (for example `http://SERVER:8719`), `CAM` is a camera's id and
`PASSWORD` is your Camdwell password. Sign in once and keep the cookie:

    curl -c jar.txt -H 'Content-Type: application/json' -d '{"password":"PASSWORD"}' http://SERVER:8719/api/signin

Every example after that uses `-b jar.txt`. Times are seconds since 1 January 1970 (UTC), as a number.
Camera ids are listed by `GET /api/state` after signing in.

## Full-quality recording

### What it is

The ordinary recording keeps the smaller stream that the wall shows. Full-quality recording connects to each
chosen camera's main stream, which is the better picture, and keeps it with its sound as ordinary fragmented MP4
files. Any player that opens MP4 opens them. Nothing is re-encoded: the video is stored as the camera sent it.

It is **off** until you choose a folder. No camera is recorded until you tick it.

It takes a second connection to each chosen camera, beside the one the wall uses.

View-only cameras (the tick box in the page that says do not record it) are about the smaller recording and the
movement checks. Full-quality recording makes its own connection, so a view-only camera that you tick here is
recorded in full quality all the same. Some cameras allow only a few
connections at once.

### Where the files go

    <folder>/<camera name>/<2026-12-01>/<camera name>-20261201T171105Z.mp4

- One file holds up to ten minutes. A closed file is never added to.
- Dates and times in the names are UTC, so they sort and mean the same on every machine.
- A camera name that a file system would not accept has the odd characters replaced. Two cameras with the same
  name do not share a folder.
- A file that is cut short (for example by a power cut) loses at most the last small piece. The video is stored
  in self-contained pieces, each starting at a complete picture.
- The folder holds a small marker file, `.camdwell-recordings`. Do not delete it.

### Switching it on

In the web page, open Settings and find Full-quality recording:

1. Type the folder's full path (it must start with `/`) and choose Use this folder.
2. Choose how many days to keep (the standard for all cameras; the choices run from 1 to 90 days).
3. Tick the cameras to record. Each ticked camera can have its own number of days.

The page shows each camera's state (Recording, or why not), how many files and how much space it holds, how many
pictures were let go because the disk was slow, and any saves the disk refused.

A new folder has to exist already and be writable by the service. Camdwell does not create the place a network
share is meant to be mounted at. A folder that was used before is accepted even when it is not there for the
moment, because a share can be away briefly. To let the service write to a folder or share, see the Linux section
of the README and the comments in `packaging/camdwell.service`.

### Limits and what happens at them

| What | How it works |
|---|---|
| Days | Per camera, 1 to 365. The standard is 5 days. A file is deleted when all of it is older than the limit. |
| Size | Per camera, in GB (1 to 100,000), through the web address only: the page has no box for it. No limit is set unless you give one. The oldest files go first. |
| Disk running low | Camdwell never takes the disk down to its last bytes. It keeps free space of 5 GB or a twentieth of the disk, whichever is more (on a small disk, a quarter). Below that, the oldest file of all, whichever camera it belongs to, is deleted first. The page then says Camdwell is keeping less than you asked for. |
| File size | A file is ended early if it reaches about 3.5 GB. A file that has run for 30 minutes with no complete picture to end it on is also ended, and what follows is let go until a complete picture comes. |
| Slow disk | Each camera has its own waiting line, up to 48 MB. If the disk cannot keep up, pictures are let go and counted rather than holding up the camera's connection. |

Switching a camera off, or switching full-quality recording off, does not delete anything. What was recorded stays
until it ages out under the rules above, as long as the folder is still the chosen one. A camera that is removed or
no longer ticked is still aged out while its folder is in use.

### Warnings

- **The disk is not connected.** If the folder was used before and its marker file is not there, Camdwell writes
  nothing, anywhere, and says so in Settings. This stops an unmounted share from filling the disk underneath it. It
  looks for the folder again every half minute and carries on by itself when it returns. A share that was only
  mounted after the server started may need the service restarted.
- **The folder is on the server's own disk.** If the folder is on the same disk as Camdwell's own files, Settings
  says so. That is fine if you meant it. If you meant a share or another disk, it is not connected: switch
  full-quality recording off, connect it, and choose the folder again.
- **Could not save, could not clear old video, disk nearly full.** Each has its own message in Settings.

### Settings through the web address

`GET /api/full` shows the state. `POST /api/full` changes it. Send any of these in a JSON body:

| Field | Meaning |
|---|---|
| `folder` | The full path. An empty string switches full-quality recording off. |
| `days` | The standard number of days, 1 to 365. |
| `cameras` | The cameras to record, as `{"CAM": {}, "OTHER": {"days": 14, "gb": 200}}`. This **replaces** the whole list: a camera left out is no longer recorded. Unknown ids are ignored. `days` and `gb` are optional. |

Example:

    curl -b jar.txt -H 'Content-Type: application/json' \
      -d '{"folder":"/mnt/recordings","days":7,"cameras":{"CAM":{"gb":200}}}' \
      http://SERVER:8719/api/full

The answer includes `on`, `path`, `days`, `available`, `notice`, `sameDisk`, `usedBytes`, `freeBytes`,
`totalBytes` and, for each chosen camera, `status`, `files`, `bytes`, `oldest`, `dropped`, `errors` and
`lastError`.

## Looking back in full quality

Looking back works through the page's timeline as before. Full-quality footage is played:

- when it is asked for, with `q=full`, and the recording has the moment; and
- when the smaller recording does not hold the moment (it is off, or does not reach back that far).

Otherwise the smaller recording plays. A moment counts as held by the smaller recording when it has a complete
picture within 15 seconds before it. Full-quality footage covers a moment when it has pictures at that moment or
within 15 seconds before it.

### Play

`GET /play/CAM.mp4?t=TIME&rate=1&q=full`

| Parameter | Meaning |
|---|---|
| `t` | The moment to start from. Required. |
| `rate` | Speed, from 0.25 to 16. The default is 1. |
| `q` | `full` asks for the full-quality recording. Any other value, or none, lets Camdwell choose. |
| `gaps` | `1` writes each picture's true length, a break in the recording included (up to 15 seconds). Without it, or with any other value, a picture is said to last a second at most. |

A recording can have breaks, when a camera dropped off its network for a few seconds. Camdwell plays across a break
of up to 15 seconds and ends the stream at a longer one. A player that adds up the lengths of the pictures to know
what moment it is showing should ask with `gaps=1`, or its clock falls behind at every break.

The answer is a stream of video that goes on until you stop reading or the recording runs out. It is meant for a
player in a page, not for saving: use a clip for that.

    curl -b jar.txt -o /dev/null --max-time 5 'http://SERVER:8719/play/CAM.mp4?t=1764600000&q=full'

### The footage map

`GET /api/footage?from=&to=`

It lists, for each camera, the stretches where footage exists: `full` for full-quality footage and `small` for the
smaller recording. `from` and `to` default to the last 24 hours (and a minute ahead). A gap of more than two
seconds shows as a break. A camera with nothing in the range is left out, and a list with nothing in it is left
out. At most 2,000 stretches are given in each list, the newest.

    curl -b jar.txt 'http://SERVER:8719/api/footage?from=1764500000&to=1764600000'

The answer looks like
`{"now": 1764600100, "cameras": [{"id": "CAM", "full": [[1764500020, 1764512000]], "small": [[1764590000, 1764600100]]}]}`.

The page asks for the last 400 days and uses the answer to draw a thin band under its timeline (for the camera
that is enlarged, or for all of them together). The timeline reaches back to the oldest full-quality footage in
that time, even when the smaller recording is off. If the smaller recording is off and there is no full-quality
footage, the page says there is nothing to look back at.

## Saving a clip

`GET /export/CAM.mp4?from=&to=`

| Parameter | Meaning |
|---|---|
| `from` | The start. The clip begins at the complete picture at or just before this moment, or, if nothing was recorded then, at the first footage after it. |
| `to` | The end. It must be later than `from`, and no more than an hour after it. |

The answer is one MP4 file, sent as a download named like `Front door 2026-12-01 17.11.05.mp4`: the camera's name
(letters, numbers, spaces, `-` and `_` are kept, anything else becomes `_`) and the moment the clip really begins,
in the server's own time zone. That moment is the complete picture the clip starts at, which can be a little
before the `from` you asked for. It has the pictures and the camera's sound exactly as recorded, with their
timing unchanged.

    curl -b jar.txt -o clip.mp4 'http://SERVER:8719/export/CAM.mp4?from=1764600000&to=1764600300'

In the web page, while you look back, there is a Save clip button with a camera and a length (1, 5 or 15
minutes), counted from the time shown. It is hidden on narrow screens (760 pixels wide or less) and appears only
when some camera has full-quality footage. Through the web address a clip can be any length up to an hour.

The clip is sent as it is read from the disk, so a download that is stopped leaves a shorter file.

Answers: `404` when there is no full-quality recording of that time, `400` when the range is wrong or longer than
an hour.

### Known limits

- A clip is up to an hour long. For more, save several.
- Clips come only from full-quality recording, not from the smaller recording.
- Where the recording has a break, the clip carries straight on with what was recorded next. The break is not
  shown as a pause.
- If the camera's settings changed during the range (a different picture size or format), the clip stops at that
  point.
- Look-back **sound**: the page plays the sound that goes with the footage. It comes from the ordinary recording
  when that holds the moment, and otherwise from the full-quality files themselves.
- The footage band in the page shows the smaller recording as well as full-quality footage. Save clip needs
  full-quality footage.
- Just after a server start, sound may be slightly out of step with the picture for a short while: see the next
  section.
- Full-quality recording is in the Linux server; the Mac app does not record in full quality itself. The Mac app
  (from 0.5.17) and the iPhone and iPad app (from 1.0.20) can save a clip from a Camdwell server's full-quality
  recording. When they look back through a Camdwell server they ask for the recording without `q=full`, so they
  are given full-quality footage only when the smaller recording does not hold the moment.

### Why picture and sound stay together

A camera's clock is never quite the server's, and some cameras number their pictures as if they sent 25 a
second whatever they really send. Left alone, the pictures would fall behind the sound again and again.
Camdwell learns how fast each camera's clock really runs, measured over many short pieces of video, and makes
each picture a little longer or shorter to match real time. The first few measurements after a start are taken at
their word, so that a camera whose clock is far out is not far out for long. For a short while after a start the
match can still be a little off.

## Rules and detections from outside

### What a rule is

A rule is one camera and one label (what was seen: `person`, `vehicle`, `cat`, `dog`, or another word). Each rule has
a secret token. A program that spots things (a tracker or detector) calls the rule's address; Camdwell then
records the moment as an event on that camera's timeline, with a picture.

The address works the way a Surveillance Station webhook does, and answers in the same words, so a tracker that
already talks to Surveillance Station needs only a new host and token.

You can have up to 200 rules. None exist until you add them.

### Adding a rule

In Settings, Detections from outside: choose a camera, type a label, and choose Add. Then, for each rule:

- **on**: a rule that is off ignores calls.
- **picture**: keep a still picture of the moment (on by default).
- **Also tell**: another address to be told about each event (see below).
- **Copy address**, **New address** (a new token; the old one stops working at once) and **Delete**.

The page also shows how many times each rule has fired and the last few things that happened.

Through the web address, `POST /api/hooks` takes one of these:

| Body | Does |
|---|---|
| `{"add": {...}}` | Adds a rule. `camera` and `label` are required. |
| `{"update": {"id": "RULE", ...}}` | Changes a rule's fields. |
| `{"delete": "RULE"}` | Deletes a rule. |
| `{"newToken": "RULE"}` | Gives a rule a new token. |

The fields are:

| Field | Meaning |
|---|---|
| `camera` | A camera id. |
| `label` | One or two plain words: letters, numbers, spaces, `_` and `-`, up to 40 characters. Kept in lower case. |
| `name` | A name for the rule. If left out, the camera's name and the label. |
| `on` | `true` or `false`. |
| `snapshot` | `true` or `false`: keep a picture. |
| `webhook` | An address to tell, starting `http://` or `https://`. An empty string removes it. |
| `schedule` | See below. `null` removes it. |
| `cooldown` | Seconds, 0 to 3600. The default is 8. |

`GET /api/hooks` lists the rules (with their tokens), the last 100 happenings, the detection address path and the
server's time zone.

    curl -b jar.txt -H 'Content-Type: application/json' \
      -d '{"add":{"camera":"CAM","label":"person","cooldown":10}}' http://SERVER:8719/api/hooks

Treat a rule's token like a password. Prefer sending it as `Authorization: Bearer TOKEN`; Camdwell also accepts the
legacy query-string form, which can show up in proxy access logs. Configure proxies to redact query strings when that
compatibility form is required. Anyone who has the token can mark that camera. Camdwell has no setting that limits
who may call the detection address: if you want that, do it in your firewall or in a proxy in front of Camdwell.

### How an outside detector posts a detection

The detector calls this address, with `GET` or `POST`. No sign-in is needed. The token is the key, sent as a bearer
header where possible.

`/webapi/SurveillanceStation/Webhook/Incoming/v1?token=TOKEN`

    curl -H 'Authorization: Bearer TOKEN' http://SERVER:8719/webapi/SurveillanceStation/Webhook/Incoming/v1

For older callers that require it, `?token=TOKEN` remains supported.

The answer comes at once, and the work is done after it:

- `{"success": true}` for a known token. This is also the answer when the rule is off or outside its schedule:
  the call is accepted but makes no event. The rule's history in Settings says why.
- `{"success": false, "error": {"code": 105}}` for an unknown or missing token.

Anything in the body of a `POST` is ignored. Only the token counts.

### What happens when a rule fires

1. If the rule is off, or outside its schedule, nothing is made. The history notes it.
2. A second call within the **cooldown** (8 seconds unless changed) joins the event the rule just made, adding to
   its end. Nothing else happens then: no new picture, and no call to the Also tell address. An event that has
   run ten minutes does not grow further: the next call starts a new one.
3. If another event on that camera is still going (it ended in the last 15 seconds and has run under ten minutes),
   from movement or from another rule, the rule's label is added to it. Otherwise a new event begins. Either way it shows on the timeline and in the Events list.
4. If the rule keeps a picture, Camdwell takes the newest complete picture of the camera (from the full-quality
   stream when that is being recorded, else from the one the wall uses) and attaches it to the event. A copy goes
   into the snapshot library. If the camera has sent no picture in the last half minute, or two pictures are
   already being made, the event has no picture.
   A view-only camera has no picture of its own unless someone is looking at it or it is recorded in full
   quality, so a rule on one may get no picture.
5. If the rule has an **Also tell** address, Camdwell tells it.

If a call arrives while an earlier call for the same rule is still waiting its turn, it adds nothing. A burst of
calls costs one piece of work.

### Schedules

A rule can be limited to certain hours. The schedule is the server's local time and its local time zone (the
page shows the zone's name under the rules). It is a week of half-hour slots from Monday 00:00: 336 characters,
each `1` (on) or `0` (off). The first 48 are Monday, the next 48 Tuesday, and so on to Sunday. A schedule of
all `1`s is the same as none. The page shows only that a rule is on a schedule: setting one is done through the
web address, with `schedule` in `add` or `update`.

A schedule that is on Monday to Friday from 08:00 to 18:00 and off otherwise could be made like this:

    SCHEDULE=$(python3 -c "print((('0'*16+'1'*20+'0'*12)*5+'0'*96))")
    curl -b jar.txt -H 'Content-Type: application/json' \
      -d '{"update":{"id":"RULE","schedule":"'"$SCHEDULE"'"}}' http://SERVER:8719/api/hooks

Daylight saving changes the hours that these slots mean, as they follow the server's clock.

### Also tell: webhooks out

When a rule with an **Also tell** address makes an event, or adds its label to one already going on that camera,
Camdwell calls that address with a
`POST` of this JSON:

    {"camera": "Front door", "cameraId": "CAM", "label": "person", "rule": "Front door person",
     "time": 1764600000.5, "event": "0123456789abcdef", "picture": "/event/0123456789abcdef.jpg"}

- It waits five seconds at most for an answer, and does not try again.
- It does not follow a redirect and keeps no cookies.
- Only one call per rule is under way at a time; a rule that fires while its last call is still waiting does not
  tell again for that firing.
- The `picture` is a path on your Camdwell server, and needs a signed-in session.
- An address that is itself a detection address of this server is refused, because the rule would fire itself
  without end.

### Moving from Surveillance Station

Surveillance Station's webhook address and answers are copied, so the tracker keeps working with a new host and
token. The rules are not imported: add them by hand.

## Snapshots

### What the library is

The picture of an event goes when the event does, which is when the recording it points into goes. On a small
disk that can be a day or two. The snapshot library keeps a copy of each picture that a **rule** made, for its own
time and size. Movement events are not copied into it.

The library is always on, but it stays empty until a rule with a picture fires.

### Where and how long

The pictures are kept inside Camdwell's own data folder, not on the full-quality folder, and the place cannot be
changed:

    <data folder>/snapshots/<camera id>/<2026-12-01>/20261201T171105Z-person-0123456789abcdef.jpg

(On the Linux service the data folder is `/var/lib/camdwell`.) The file name is the picture's id: the moment (UTC),
the label and the event.

| What | How it works |
|---|---|
| Days | 1 to 365. The default is 30. |
| Size | 0.1 to 1000 GB. The default is 2. |

Whichever limit is reached first decides, and the oldest pictures go first. Camdwell checks every ten minutes, and
soon after you change a limit or when a burst of pictures runs past the size. Camdwell deletes only files that
are named the way it names its own. Other files in the folder are left alone.

### In the page

Settings, Snapshots shows the two limits, how many pictures there are and how much they take, and the newest
12. If there are more, Show more adds 48 each time, up to 500. Choosing a picture opens it.

### Web addresses

`GET /api/snapshots?camera=&from=&to=&limit=`

| Parameter | Meaning |
|---|---|
| `camera` | Only this camera id. |
| `from`, `to` | Only pictures in this range of times. |
| `limit` | How many, 1 to 500. The default is 100. |

Newest first. The answer has `snapshots` (each with `id`, `camera`, `label`, `time`, `event` and `bytes`), the
current `days` and `gb` limits, `usedBytes` and `count`.

    curl -b jar.txt 'http://SERVER:8719/api/snapshots?camera=CAM&limit=20'

`POST /api/snapshots` with `{"days": 14}`, `{"gb": 5}` or both changes the limits. Values out of range are refused.

    curl -b jar.txt -H 'Content-Type: application/json' -d '{"days":14,"gb":5}' http://SERVER:8719/api/snapshots

`GET /snapshot/ID.jpg` returns one picture, where `ID` is a picture's `id`. Only a picture that is in the library
now is found.

    curl -b jar.txt -o picture.jpg 'http://SERVER:8719/snapshot/20261201T171105Z-person-0123456789abcdef.jpg'

## Live-sound catch-up in the apps

In the Mac and iPhone apps, live sound stays close behind the picture. The picture is shown the moment it
arrives, so sound that piled up (a stall on the network made up in a burst, or a camera whose clock runs a little
fast) would otherwise be heard late for as long as you watched. Now, when live sound has been more than about
0.15 seconds behind for two seconds, the late part is let go until it is within about 0.05 seconds. Sound that
comes in bursts but empties between them, as it can through a relay or over a slow link, is not cut. Recorded
footage is not caught up this way: its sound is only ever held to a second.
