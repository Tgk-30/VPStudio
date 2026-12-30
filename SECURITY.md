# Security

## Reporting a problem

Please do not open a public issue for a security problem.

Use GitHub's private form instead: open this repository's **Security** tab and choose **Report a vulnerability**. If that button is missing, open an issue that says only that you need a private way to report something, with no details.

Include:

- the version and build from the app's Settings
- where it happened: a headset or the simulator, and the visionOS version
- the steps, and what an attacker could gain
- a small sample file or a made-up server reply, if one is needed

Never send real keys, tokens, passwords, signed links or private media.

This is a small project, so replies may take some time. Fixes go into the newest version only.

## What matters most here

- keys, tokens or server passwords leaving the system keychain, or appearing in logs or exports
- a source, server or file that makes the app contact an address it should refuse
- a media, subtitle, playlist, archive or room file that crashes the app or runs code
- one YAWF Stream viewing profile seeing another's data

Problems in a service you connect, or in a library we bundle, are best reported to that project as well.

## If you posted a key by accident

Revoke it at the service that issued it first. Deleting the post is not enough.
