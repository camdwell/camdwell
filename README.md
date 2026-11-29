# Camdwell

Camdwell finds the cameras on your network and shows them all on one screen. It records them, lets you look
back through the day, and moves the cameras that can move. Your video stays on your own disk: there is no
account and no cloud.

**Status: under development.** It works on the author's cameras (Hikvision, Uniview and generic ONVIF models).
Expect rough edges and please report what does not work.

![The Camdwell camera wall in a browser, with six cameras and the look-back timeline](docs/wall.jpg)

*Camera pictures are blurred in this screenshot for privacy.*

## What it does

- **Finds cameras for you.** ONVIF discovery, UPnP, Bonjour and a sweep of the local network. You type one
  username and password and Camdwell tries it on the cameras it found, at most twice per camera.
- **Live wall.** Every camera on one screen, straight from the camera with no re-encoding.
- **Recording and look-back.** Records what the camera sends, keeps the number of days you choose, and never
  fills the disk to the last byte. A timeline lets you go back to any moment.
- **Pan, tilt and zoom** for cameras that support it, with their saved positions.
- **Health warnings** when a camera drops out or sends video that will not play smoothly.

## Two ways to run it

| | Mac app | Linux server |
|---|---|---|
| For | A Mac that is on when you want to watch | A small always-on machine or a Proxmox container |
| You use it through | The app | A web page, from any device on your network |
| Needs | macOS 14 or later, Apple silicon | Debian 13 or Ubuntu 24.04, 64-bit Intel/AMD |

### Linux

Download `camdwell-<version>-linux-x86_64.tar.gz` from the releases page, then:

    tar xzf camdwell-*-linux-x86_64.tar.gz
    cd camdwell-*-linux-x86_64
    sudo sh install.sh

Open `http://<that machine>:8719` in a browser and choose a password. Camdwell runs as its own service
account (`camdwell`), keeps its files in `/var/lib/camdwell`, and starts at boot.

To record to another disk, mount it, then allow the service to write there:

    sudo systemctl edit camdwell      # add:  [Service]  ReadWritePaths=/mnt/your-disk

and choose the folder under Settings in the web page.

### Proxmox

Run this in the Proxmox VE host's shell. It creates a small Debian 13 container (2 cores, 1 GB memory, 8 GB
disk) with Camdwell running in it, and prints the address to open:

    bash -c "$(curl -fsSL https://raw.githubusercontent.com/camdwell/camdwell/main/proxmox/ct/camdwell.sh)"

The script uses the Proxmox VE community-scripts build engine but lives in this repository; Camdwell is not
listed on the community-scripts site.

### Mac

Download the disk image from the releases page, open it and drag Camdwell to Applications. The first time
it runs, macOS asks to let it find devices on your local network: choose Allow.

## Building from source

    swift build -c release            # the server (camdwell) and the test tool (camdwell-scan)
    swift test
    cd App && xcodegen generate       # the Mac app; then build the Camdwell scheme in Xcode

Everything is written in Swift with no third-party code: `Sources/CamKit` is the shared engine (discovery,
ONVIF, RTSP, recording), `Sources/camdwell` the Linux server and its web page, `App/` the Mac app.

## Privacy

Camdwell talks to your cameras and to nothing else. It sends no usage data. Remote viewing is off unless you
turn it on.
