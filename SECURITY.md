# Security

Camdwell stands between people and their cameras, so security reports are taken seriously and are welcome.

## Reporting a vulnerability

**Please do not open a public issue for a security problem.** Report it privately, one of two ways:

1. On GitHub: the repository's **Security** tab, then **Report a vulnerability**. Only the maintainer sees it.
2. By email: support@camdwell.com, with "Security" in the subject.

Please include:

- which Camdwell it is (Linux server, Mac app, iPhone and iPad app) and its version;
- what an attacker could do, and what they would need first (to be on the same network, to be signed in, to control a camera…);
- the steps to reproduce it, or a proof of concept.

**Never send a real password, token or camera address.** Replace them with made-up ones.

## What to expect

Camdwell is a small project with one maintainer, so these are intentions rather than guarantees:

- an answer within a few days to say the report was received;
- an assessment, and a plan if it is confirmed, within two weeks;
- a fix in a new release, with credit to you in the release notes unless you would rather not be named.

Please give a reasonable time for a fix to be released before you publish details.

## Supported versions

Only the latest release of each app receives security fixes. Camdwell is under development and older versions are not maintained; please update before reporting.

## In scope

- The Linux server and its web page: signing in, sessions, the HTTP interface, anything reachable from the network.
- The Mac, iPhone and iPad apps.
- How Camdwell stores camera and recorder logins.
- How Camdwell handles what cameras and recorders send it (RTSP, ONVIF, discovery replies, video and sound). A camera on the network should not be able to crash or take over Camdwell.
- The Linux installer, the service file and the Proxmox script in this repository.

## Out of scope

- Weaknesses in the cameras and recorders themselves. Report those to their makers.
- Problems that need a setup the documentation warns against, such as putting the server on the internet without HTTPS in front of it.
- Attacks that need administrator access to the machine Camdwell runs on.
- Third-party services you put in front of Camdwell (Cloudflare, a VPN, a reverse proxy).

## Things worth knowing

- Camdwell talks to your cameras and your own servers, and sends no usage data. Switching on recognition downloads its
  library and model once (checked against fixed fingerprints); choosing a Cloudflare tunnel in the Mac app downloads
  Cloudflare's connector.
- Remote viewing is off unless you turn it on. The safest way to watch from outside is a private network (a VPN or Tailscale) to your home.
- The Linux server runs as its own unprivileged account under a hardened service, and may write only to its own folder unless you allow more. (The Proxmox container's service is hardened less tightly than the Linux download's; the container itself is unprivileged.)
- Camera streams (RTSP) are usually not encrypted on your own network. Keep cameras on a network you trust and never forward their ports to the internet.
