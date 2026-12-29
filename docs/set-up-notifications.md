# Set up notifications

Notifications are optional. iOS doesn't let an app keep checking for email by itself, so something that is always on has to hear from Gmail and wake your device. That is the relay in [relay/](../relay), a small Cloudflare Worker you run yourself. It never sees your email or your Google sign-in: see [Privacy and security](privacy-and-security.md#notifications).

Finish [Set up Google sign-in](set-up-google.md) first. You also need a paid Apple Developer account and a free Cloudflare account. This is expected to stay within the free allowances of Google Pub/Sub and Cloudflare for personal use, but check their current prices.

Keep the names and keys below out of Git.

## 1. Apple

In [Certificates, Identifiers & Profiles > Keys](https://developer.apple.com/account/resources/authkeys/list), create a key with **Apple Push Notifications service (APNs)**, for both sandbox and production. Download the `.p8` file, which Apple offers only once, and note its **Key ID** and your **Team ID**.

## 2. The relay

In `relay/`, with [Wrangler](https://developers.cloudflare.com/workers/wrangler/):

1. If you set your own `NIGHTJAR_BUNDLE_ID`, change `BUNDLE_ID` in `wrangler.jsonc` as well.
2. Run `npx wrangler deploy` and note the address it gives you.
3. Add each of these with `npx wrangler secret put NAME`:

| Name | What it is |
| --- | --- |
| `APNS_KEY` | everything in the `.p8` file |
| `APNS_KEY_ID` | the key's ID |
| `APNS_TEAM_ID` | your Apple team ID |
| `RELAY_KEY` | a long random text you make up, such as from `openssl rand -hex 32` |
| `PUBSUB_AUDIENCE` | the relay's address followed by `/gmail` |
| `PUBSUB_ACCOUNT` | the service account from the next step |

## 3. Google

In the same Google Cloud project as your sign-in:

1. Enable the **Cloud Pub/Sub API**.
2. Create a service account with no roles, such as `nightjar-relay`. It only identifies Google's messages to the relay.
3. Create a topic, such as `nightjar`, without a default subscription. Give Gmail's own service account the role **Pub/Sub Publisher** on it, from **Show info panel > Add principal**. Google's [push notification guide](https://developers.google.com/workspace/gmail/api/guides/push#grant_publish_rights_on_your_topic) has its address.
4. Create a subscription to it. Choose **Push**, enter the relay's address followed by `/gmail`, turn on **Enable authentication**, choose the service account, and set the audience to the same address. Set **Expiry period** to **Never expire**, or Google deletes it after a month without use.

## 4. The app

Add these to `Config/Local.xcconfig`, then run `xcodegen generate` and build:

```xcconfig
NIGHTJAR_ALERT_TOPIC = projects/<your-project-id>/topics/nightjar
NIGHTJAR_RELAY_HOST = <your relay's address, without https://>
NIGHTJAR_RELAY_KEY = <the same as RELAY_KEY>
```

Then turn on **Settings > Notifications > New email**. If any of the three is missing, it says **Not available** and names what is missing.

## If they don't arrive

- **"Couldn't turn on notifications"**: Google or the relay refused. Check the topic's name and its Publisher role, and that `NIGHTJAR_RELAY_KEY` matches.
- **Turned on, but nothing comes**: look at the subscription's **Metrics** in Google Cloud. Reports that aren't acknowledged mean `PUBSUB_AUDIENCE` or `PUBSUB_ACCOUNT` doesn't match. If they are, look at `npx wrangler tail` for Apple's reason.
- **They stop after 7 days**: a Google project in **Testing** ends sign-ins after 7 days, and notifications use the same one. Sign in again and they carry on.
