## Optional YAML settings

The web page works without YAML. Open **Settings → Advanced · YAML & settings files** to see the paths in use
and download a [commented example](config.example.yaml). The example changes nothing until you
uncomment a section and its settings.

| File in the container | Default Compose location on the host | Purpose |
| --- | --- | --- |
| `/var/lib/camdwell/config.yaml` | `./camdwell/config.yaml` | Optional overrides, read at startup |
| `/var/lib/camdwell/settings.json` | `./camdwell/settings.json` | Private web settings and authentication data |
| `/var/lib/camdwell/cameras.json` | `./camdwell/cameras.json` | Private camera list and logins |

On Synology, look for the host folder mapped to `/var/lib/camdwell`. For example, if the host side is
`/volume1/docker/camdwell`, save the file as `/volume1/docker/camdwell/config.yaml`. Keep both JSON files and
their backups private. Never paste credentials or webhook URLs into YAML.

For a simple starting point, put these lines in a new file. Back up an existing file before editing it.

```yaml
motion:
  sensitivity: medium
```

Use two spaces under each section, plain unquoted values and lowercase `true` or `false`. Only the fields in the
example are supported. Lists, anchors, tags and substitutions are not supported. Shortening retention may delete
existing footage. Event-only recording needs motion enabled or an incoming trigger.

Validate a new or changed file before restarting. There is nothing to validate without a config.yaml, and the
command then reports an error. With the container already running, use
`docker compose exec camdwell camdwell --data /var/lib/camdwell --check-config`. This checks the file on disk without
changing the running process. Invalid files prevent startup. Correct the indicated line before restarting.

YAML controls only the fields you set. Remove an override and restart to restore the previous web value.
The command-line
`--config FILE` takes precedence over `CAMDWELL_CONFIG`, then the default `config.yaml` in the data folder.
An explicitly configured path must exist and be readable by the container user. Use `--example-config` to print
the template. Set the time zone in Compose and storage destinations in Settings.

## Optional NVIDIA decoding

Use the regular Compose file on CPU-only machines, including NAS devices without a supported GPU.
The optional [NVIDIA overlay](compose.nvidia.yaml) requests one GPU for decoding
H.264 and HEVC pictures used by motion detection. Recordings still copy the incoming streams directly.
Object recognition, motion analysis, scaling and JPEG generation remain on CPU.

1. Use a Linux AMD64 host with a compatible NVIDIA GPU, the NVIDIA driver and
   [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
   already configured for Docker. Check that the GPU supports NVDEC for your camera codec.
2. Put the overlay beside your Compose file, with service name `camdwell`. Use a Camdwell image containing
   this feature. Keep your own storage mounts, time zone
   and networking. The supplied overlay enables NVIDIA automatically.
3. Check the merged configuration with `docker compose -f compose.yaml -f compose.nvidia.yaml config --quiet`.
   When ready, start it with `docker compose -f compose.yaml -f compose.nvidia.yaml up -d`.
4. Open **Settings → Movement and objects** with motion detection enabled. Reopen after the cameras have
   delivered several keyframes. Active counts only streams that produced a decoded picture. A camera that
   fails NVIDIA decoding switches to CPU. Restart the service after correcting a driver problem.

If the container already has NVIDIA access, use the following in the optional `config.yaml` instead of the
overlay's `CAMDWELL_DECODER` setting. YAML wins over the environment. The file alone cannot grant GPU access.

```yaml
hardware:
  decoder: nvidia
```

Use `cpu` to disable hardware decoding. Docker itself may refuse to start a service requesting a missing GPU.
In that case remove the NVIDIA overlay and use the regular Compose file. The per-camera fallback works only
after Docker has started the container. Do not enable privileged mode or pass through every device.

## Camera formats and live detection boxes

In **Add Cameras → Add by stream address**, auto-detect an RTSP feed or verify that its camera advertises
H.264 or H.265. For a multipart MJPEG camera use its local numeric HTTP or HTTPS stream address. Use
separate credentials and HTTPS for private logins. The server converts MJPEG video to silent H.264 at
10 frames per second using FFmpeg. Check for a moving picture after adding it. Saving the address alone
does not establish that the camera connected.

**Boxes on** shows recent motion in amber and recognised objects in green when enabled. This preference
is saved in the browser. Boxes use the analysis stream, expire after 2.5 seconds and are absent from
playback and downloads. The main and analysis streams should show the same field of view.

In the enlarged live view, **Original** avoids conversion. H.264, H.265 and MJPEG conversion use the
standard feed. Browser HEVC support varies. **Record 10 s** downloads a silent video in the selected
format, defaulting to H.264. For existing full-quality footage, select **Save as** in Recordings or use
the timeline selector. Original preserves source video and audio. Conversions use H.264 or HEVC in MP4,
or MJPEG in MOV, with AAC when sound exists. Conversion is CPU work with a limit of two concurrent jobs.
A watch-only account can use one of the two. A converted live view ends after one hour and then starts
again by itself.
Scheduled storage retains the recorder's native formats. A change to the browser selector does not
transcode the archive.
