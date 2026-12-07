# Contributing to Camdwell

Thank you for wanting to help. Camdwell is a small project with one maintainer, so the most useful contributions are
often the simplest.

## The most useful thing: tell us about your camera

Camdwell is tested on a handful of cameras. If yours works, or does not, [open an issue](https://github.com/camdwell/camdwell/issues/new/choose)
with the make, the model and what happened. A camera that does not work is a bug worth fixing.

**Never post a password, a token or a public address of a camera.** Replace them with made-up ones.

## Questions and ideas

- Read the [wiki](https://github.com/camdwell/camdwell/wiki) first; the answer may be there.
- Then open an issue. Say which Camdwell you use (Linux server, Mac app, iPhone or iPad app) and its version.
- Security problems go through the [security policy](SECURITY.md), not a public issue.

## Changing the code

Please open an issue before starting anything large, so nobody builds something that cannot be merged.

### Building and testing

    swift build -c release --product camdwell     # the server; the tests start this real program
    swift test                                    # or ./run-fake-camera-tests.sh with only Apple's command-line tools

    cd App && xcodegen generate                   # the Mac app; build the Camdwell scheme in Xcode
    cd iOS && xcodegen generate                   # the iPhone and iPad app

The tests run against fake cameras built into the test suite, so no real camera is needed. They pass on macOS and on
Linux (Debian 13, Swift 6). Two brand tests (Aqara and Eufy) are recorded as known issues.

### What a change should look like

- **No third-party code.** Camdwell is written in Swift with no dependencies. The one exception is the C header of
  ONNX Runtime in `Sources/COrt`, for recognition; the library is downloaded at run time. Please keep it that way.
- **Never re-encode.** Video is shown and recorded exactly as the camera sends it.
- **Be careful with cameras.** Cameras lock accounts after wrong passwords: nothing may retry a login on its own.
- **Private by default.** Nothing may contact anything but the user's own cameras and servers, apart from downloads the
  user starts by switching a feature on (the recognition library and model, Cloudflare's connector). No usage data.
- **Plain words.** Comments and messages are written so a newcomer can follow them. Say what happens, not the jargon for it.
- **Tests with the change.** A fix comes with a test that fails without it, where that is possible.
- **One thing per pull request**, with a description of what it changes and how you checked it.

### Licence

Camdwell is licensed under the [GNU Affero General Public License v3.0](LICENSE). By contributing you agree that your
contribution is licensed the same way.

## Conduct

Be kind. See the [code of conduct](CODE_OF_CONDUCT.md).
