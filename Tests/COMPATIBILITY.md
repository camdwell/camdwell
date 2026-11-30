# Camera compatibility: simulated, not measured

**This is a simulation built from published behaviour. It is not a test on real hardware.** Every row below was produced by
running CamKit's real login, ONVIF, PTZ and RTSP code against a fake camera on 127.0.0.1 that plays back what public sources
(vendor guides, open-source captures, bug reports) say the make does. A PASS means "CamKit handles the behaviour we found
written down". It does not mean a camera of that make works: firmware differs, and some facts could only be assumed (see the
evidence column and the profile files). Where a profile says "assumed" the fact is this suite's guess, with the reason beside it.

Run it: `./run-fake-camera-tests.sh` (about one minute). Rebuild the table: `python3 Tests/make-compatibility-table.py`
(reads `.build/fake-camera-results/`, which the tests write).

How to read the columns:

- PASS: the capability worked against the profile. FAIL: it did not (each FAIL is a documented, expected failure in the tests).
- NOT SIMULATED: the profile has no such thing to test. For "sound" the profile's main stream has no audio track; for
  "turn and zoom" the camera is fixed (CamKit correctly reads it as unable to turn) or the make has no ONVIF to steer it with;
  for "wrong password" the make asks for no login. It says nothing about the real camera.
- login = CameraLogin.login (ONVIF listing, then the stream-address guesses). live video = RTSP DESCRIBE, SETUP, PLAY and the
  first whole video keyframe (also handed to the system's video decoder where this Mac has one). sub stream = the lighter stream
  the wall would pick. sound = audio detected and delivered. wrong password = refused cleanly with at most one wrong login sent
  over ONVIF and one over RTSP, and one from the player.
- evidence: how many of the profile's facts carry a source URL. "good" is 70% or more, "partial" 40% or more, "low" below that.

## Table

| profile | login | live video (main) | sub stream | sound | turn and zoom | wrong password | evidence |
|---|---|---|---|---|---|---|---|
| Hikvision (fixed camera, H.264) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | good (12 of 15 facts sourced) |
| Hikvision (PTZ dome, H.265 main) | PASS | PASS | PASS | NOT SIMULATED | PASS | PASS | good (15 of 20 facts sourced) |
| Hikvision recorder (3 channels) | PASS | PASS | PASS | NOT SIMULATED | NOT SIMULATED | PASS | good (13 of 17 facts sourced) |
| Dahua (fixed camera, H.265 main + H.264 sub) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | good (9 of 11 facts sourced) |
| Dahua (PTZ, assumed layout) | PASS | PASS | PASS | PASS | PASS | PASS | partial (8 of 12 facts sourced) |
| Amcrest (Dahua OEM) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (2 of 3 facts sourced) |
| Lorex (Dahua OEM) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | low (0 of 1 facts sourced) |
| Reolink (E1 Zoom style, H.264) | PASS | PASS | PASS | PASS | PASS | PASS | partial (5 of 8 facts sourced) |
| Reolink (TrackMix style, H.265 main) | PASS | PASS | PASS | PASS | PASS | PASS | partial (6 of 10 facts sourced) |
| TP-Link Tapo (C210 style) | PASS | PASS | PASS | PASS | PASS | PASS | partial (5 of 9 facts sourced) |
| Uniview (PTZ dome) | PASS | PASS | PASS | PASS | PASS | PASS | partial (4 of 9 facts sourced) |
| Axis (fixed camera) | PASS | PASS | PASS | NOT SIMULATED | NOT SIMULATED | PASS | partial (5 of 10 facts sourced) |
| Eufy (NAS/RTSP feature, Basic login) | FAIL | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (2 of 4 facts sourced) |
| Ubiquiti UniFi Protect (RTSP share link) | PASS | PASS | PASS | PASS | NOT SIMULATED | NOT SIMULATED | partial (3 of 5 facts sourced) |
| Foscam | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (2 of 4 facts sourced) |
| Annke (Hikvision OEM) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | low (0 of 1 facts sourced) |
| EZVIZ (Hikvision consumer line, RTSP only) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | low (0 of 2 facts sourced) |
| Imou (Dahua consumer line) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | low (0 of 1 facts sourced) |
| Aqara (Camera Hub G5 Pro, RTSP) | FAIL | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (3 of 6 facts sourced) |
| Hanwha / Wisenet | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (2 of 5 facts sourced) |
| Bosch (AUTODOME PTZ) | PASS | PASS | PASS | NOT SIMULATED | PASS | PASS | partial (3 of 6 facts sourced) |
| Vivotek | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | partial (2 of 4 facts sourced) |
| Wyze (legacy RTSP firmware) | PASS | PASS | PASS | PASS | NOT SIMULATED | PASS | low (1 of 4 facts sourced) |

Details (what each line of the table was made of):

- **Hikvision (fixed camera, H.264)** (`hikvision`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /Streaming/Channels/101
- **Hikvision (PTZ dome, H.265 main)** (`hikvision-ptz`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: NOT SIMULATED, this profile's main stream has no sound track
  - turnAndZoom: PASS, move, stop, 8 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /Streaming/Channels/101
- **Hikvision recorder (3 channels)** (`hikvision-nvr`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 3 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: NOT SIMULATED, this profile's main stream has no sound track
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **Dahua (fixed camera, H.265 main + H.264 sub)** (`dahua`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /cam/realmonitor?channel=1&subtype=0
- **Dahua (PTZ, assumed layout)** (`dahua-ptz`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: PASS, move, stop, 2 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /cam/realmonitor?channel=1&subtype=0
- **Amcrest (Dahua OEM)** (`amcrest`): ports ONVIF 80, RTSP 554; OEM of dahua
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /cam/realmonitor?channel=1&subtype=0
- **Lorex (Dahua OEM)** (`lorex`): ports ONVIF 80, RTSP 554; OEM of dahua
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /cam/realmonitor?channel=1&subtype=0
- **Reolink (E1 Zoom style, H.264)** (`reolink`): ports ONVIF 8000, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: PASS, move, stop, 0 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /h264Preview_01_main
- **Reolink (TrackMix style, H.265 main)** (`reolink-4k`): ports ONVIF 8000, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: PASS, move, stop, 1 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **TP-Link Tapo (C210 style)** (`tapo`): ports ONVIF 2020, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: PASS, move, stop, 1 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /stream1
- **Uniview (PTZ dome)** (`uniview`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: PASS, move, stop, 2 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /media/video1
- **Axis (fixed camera)** (`axis`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, one stream only: the wall uses the main stream
  - sound: NOT SIMULATED, this profile's main stream has no sound track
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /axis-media/media.amp
- **Eufy (NAS/RTSP feature, Basic login)** (`eufy`): ports ONVIF none, RTSP 554
  - login: FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, one stream only: the wall uses the main stream
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: NOT SIMULATED, no ONVIF on this make, so nothing to steer it with
  - wrongPassword: PASS, refused; scan sent it 1x (ONVIF 0, RTSP 1), player 1x
- **Ubiquiti UniFi Protect (RTSP share link)** (`unifi`): ports ONVIF none, RTSP 7447
  - login: PASS, share link asked directly: RTSP 200 H264; by address alone: noVideo: It answers video requests but none of the usual stream addresses exist on it.
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: NOT SIMULATED, no ONVIF on this make, so nothing to steer it with
  - wrongPassword: NOT SIMULATED, this make asks for no login
- **Foscam** (`foscam`): ports ONVIF 888, RTSP 88
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **Annke (Hikvision OEM)** (`annke`): ports ONVIF 80, RTSP 554; OEM of hikvision
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /Streaming/Channels/101
- **EZVIZ (Hikvision consumer line, RTSP only)** (`ezviz`): ports ONVIF none, RTSP 554; OEM of hikvision
  - login: PASS, ok via the maker's usual stream address, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: NOT SIMULATED, no ONVIF on this make, so nothing to steer it with
  - wrongPassword: PASS, refused; scan sent it 1x (ONVIF 0, RTSP 1), player 1x
- **Imou (Dahua consumer line)** (`imou`): ports ONVIF 80, RTSP 554; OEM of dahua
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h265 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcma 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): PASS, /cam/realmonitor?channel=1&subtype=0
- **Aqara (Camera Hub G5 Pro, RTSP)** (`aqara`): ports ONVIF none, RTSP 8554
  - login: FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: NOT SIMULATED, no ONVIF on this make, so nothing to steer it with
  - wrongPassword: PASS, refused; scan sent it 1x (ONVIF 0, RTSP 1), player 1x
- **Hanwha / Wisenet** (`hanwha`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, pcmu 8000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **Bosch (AUTODOME PTZ)** (`bosch`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: NOT SIMULATED, this profile's main stream has no sound track
  - turnAndZoom: PASS, move, stop, 2 saved view(s)
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **Vivotek** (`vivotek`): ports ONVIF 80, RTSP 554
  - login: PASS, ok via ONVIF, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, h264 320x180, keyframe decoded
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: NOT SIMULATED, fixed camera: correctly read as unable to turn
  - wrongPassword: PASS, refused; scan sent it 2x (ONVIF 1, RTSP 1), player 1x
  - without ONVIF (stream-address guesses only): FAIL, noVideo: It answers video requests but none of the usual stream addresses exist on it.
- **Wyze (legacy RTSP firmware)** (`wyze`): ports ONVIF none, RTSP 554
  - login: PASS, ok via the maker's usual stream address, 1 channel(s)
  - liveMain: PASS, h264 640x360, keyframe decoded
  - subStream: PASS, one stream only: the wall uses the main stream
  - sound: PASS, aac 16000 Hz
  - turnAndZoom: NOT SIMULATED, no ONVIF on this make, so nothing to steer it with
  - wrongPassword: PASS, refused; scan sent it 1x (ONVIF 0, RTSP 1), player 1x

## Defects found by this suite

Eleven defects in CamKit were found by these tests, and all eleven are fixed; their tests are ordinary tests now, not expected
failures. One more known issue (the Eufy and Aqara addresses) is left open on purpose.

Fixed:

- RTSPClient.swift:155-157: a negative Content-Length in an RTSP answer trapped (the app exited). Now read as no body; a body over
  1 MB closes the stream with a message.
- Auth.swift:39: Digest was always answered with MD5. Now `algorithm` is read: MD5 (the default), MD5-sess, SHA-256, SHA-256-sess;
  of several offers the strongest is answered.
- Onvif.swift:63 (`blocks`): a lazy regex over an answer with many unclosed tags. Now one linear pass, and an answer over 1 MB is
  not searched. (The suite's "huge" case spent most of its 48 s elsewhere: see Tests/FakeCameraTests/HostileTests.swift.)
- RTSPClient.swift:84: a recorder that hangs up after its 401 is reconnected to once, as `CameraLogin.describe` already did.
- RTSPClient.swift:190: a `stale=true` challenge with a new nonce is answered once more; a refusal is reported only if that fails.
- RTSPClient.swift:228: the keep-alive follows `timeout=` of the Session header (half of it, between 5 s and 30 s); 20 s if none.
- RTSPClient.swift:75: DESCRIBE, SETUP and PLAY together have 30 s.
- Onvif.swift:231-244: with more than 32 slots listed, slots with no name are dropped before the list is cut, so a view saved in
  slot 50 is kept (the Hikvision dome now lists its 8 named views, not 40 mostly empty ones).
- Login.swift:61: manufacturer "NONE", "N/A", "Unknown" or empty is replaced by the scan's brand.
- Login.swift:21-26: `describe` trusts a reply only once its headers have ended.
- Onvif.swift:121 and Net.swift:200: chunked ONVIF answers are decoded, and an answer is no longer read past its Content-Length.

Still expected failures (asserted as known issues in the tests; if CamKit is fixed the test says so and the marker should be removed):

- Eufy and Aqara: login FAIL when only the address is known. Their stream paths (`/live0`, port 8554 `/...`) are not in
  `CameraLogin.usual` (Sources/CamKit/Login.swift:6); the video itself plays once the full address is typed in. Not one of the eleven;
  adding addresses to that list changes what a scan tries on every camera, so it is left to the maintainers.

## Not covered

Real cameras, TLS (rtsps, https), RTSP over HTTP/UDP, WS-Discovery and the network sweep (CamDiscovery is not run: it would
look at the real network), the relay helper, recorder playback addresses, multicast, and Wyze's current firmware (only the
retired RTSP firmware is documented).
