# Camdwell (working name)

Phase 1 of a camera app anyone can install: find the cameras and video recorders on the local network.

    swift build -c release
    .build/release/camdwell-scan            # table
    .build/release/camdwell-scan --json     # for the app

How it looks: ONVIF discovery, UPnP and Bonjour announcements, then a sweep of the local /24 for the
ports cameras keep open, then one unauthenticated question to each candidate (RTSP OPTIONS/DESCRIBE,
ONVIF GetSystemDateAndTime, the web page's Server header and title). It never logs in and never tries
a password.

`CamDiscovery` is the library the app will use; `camdwell-scan` is a command-line front end for testing it.
