## Set up the recorder

1. Create your Camdwell password. Use **Add by address** for direct entry with separate login fields. For discovery, choose **Find My Cameras**. The supplied Compose file uses host networking, which discovery needs. Discovery may find nothing with bridge networking. Select cameras sharing a login. **Open camera** opens a separate browser tab on the local network. Camdwell uses a matching HTTP or HTTPS service origin when known and otherwise tries HTTPS. Some cameras use another port or have no web interface. Verify the device and connection before signing in.
2. In **Settings**, check recording storage. Set the container's local time zone to your own before using schedules. Confirm the displayed zone.
3. Open **Set up recording** and choose a camera. **Always record** is the existing default. **Events only** keeps video around local motion or incoming detection hooks. **Custom schedule** applies continuous, event or off periods to selected weekdays in half-hour steps. Split overnight periods at midnight. Press **Apply range**, then **Save plan**.
4. Optional motion zones use the camera still. Select three or more points, add the zone, then save. Up to eight zones are combined. They only select local motion. They do not mask images, disable external triggers, stop live viewing or suppress separate event snapshots. Allow at least 15 samples for the motion detector to learn a new scene.
5. Event timing defaults to five seconds before and twenty after. Choose 0–15 seconds before and 1–120 after. Each recording quality buffers up to 32 MB in RAM, starting at a keyframe, and an event recording runs on to the next keyframe, for up to two minutes. With keyframes far apart a recording is longer than the times chosen. Very high bitrates can shorten pre-roll. Reconnecting clears pending media. Check a real event and play it back before depending on event-only recording.

## Home Assistant and push notifications

- Create a Webhook trigger with a fresh random ID, local access only and POST allowed. Use HTTPS where available. Treat the URL as a secret. The recorder needs to reach the Home Assistant host.
- In **Settings → Home Assistant**, expand **Push notifications on your phone**. Enter the notification action from the Companion app, select alerts and copy the generated Choose action to the webhook automation. Save and enable it. Camera names and labels are omitted from push messages by default.
- Paste the webhook URL in Camdwell and connect. A test runs the automation. Verify the trace in Home Assistant and check the phone. HTTP 200 alone does not confirm delivery.
- The webhook posts JSON with source camdwell, kind, camera name, label and Unix time. Kinds are motion, detection, raised, cleared and test. External detections merged during a cooldown extend the recording without a second push. No footage is sent. This integration is best effort with a five-second timeout. It is independent of existing alert and individual rule destinations. Disconnect it before retiring the automation.
- Push delivery is through Home Assistant Companion.

## Read-only API and MCP

Use **Settings → API & MCP** from an owner session. HTTPS is recommended, because the token travels with every request. Give each client a separate name. Choose an expiry of 1, 7, 30 or 90 days. Up to 20 active tokens are allowed. Copy the masked token once, keep it in a secret store, and revoke it when done. The token grants metadata for all cameras. Keep tokens out of URLs, chat, screenshots, configuration checked into Git and logs.

Use the Authorization header with the Bearer scheme. REST GET routes are /api/v1/cameras, /api/v1/events and /api/v1/recordings. For a direct MCP client use the displayed /mcp endpoint and a bearer token supplied by the client secret store. Stateless JSON over HTTP POST supports protocol 2025-06-18, initialize, initialized notifications, ping, tools/list and tools/call. Tool names are cameras, events and recordings. They take no arguments. Browser origins and query parameters are rejected. No OAuth discovery, image or video access, camera controls or settings writes are provided. Treat names and labels returned to AI clients as untrusted data.

Events cover up to 50 entries from the last day. Recording spans are Unix seconds, up to 20 per quality per camera from the last day. Camera status indicates whether the server currently sees a live feed. A live-only feed may be idle.

## References

[Home Assistant webhooks](https://www.home-assistant.io/triggers/webhook/) · [Companion notifications](https://companion.home-assistant.io/docs/notifications/notifications-basic/) · [HomeKit Bridge](https://www.home-assistant.io/integrations/homekit/) · [Apple HomeKit](https://developer.apple.com/documentation/homekit/enabling-homekit-in-your-app) · [MCP transport](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports)
