# SecureChat

> Zero-knowledge, self-hosted, end-to-end encrypted messaging. No phone number. No third party. No stored messages. You own the server. You own the keys.

---

## Download & Try It

**Current APK (Android debug build):**
[Download SecureChat APK](https://drive.google.com/file/d/1KyhDpT0v3hu7hL1XWRP2J8-YFL3j9vHz/view?usp=drive_link)

> This is an early debug build. It works. It is not yet production-signed. Install via sideload — enable "Install from unknown sources" in your Android settings.

---

## What Is This?

SecureChat is a private messaging app built on a simple principle: **the server should know nothing.**

Most encrypted messaging apps — even Signal — still control the servers. That means they decide who can use the platform, they can be subpoenaed, and they can be shut down. SecureChat is different. You deploy your own server. You control who joins. The server is a blind relay — it never sees message content, never stores messages, and has no knowledge of your identity beyond a public key.

This is not a consumer product yet. It is a working proof of concept being actively developed, and the community is invited to audit, fork, contribute, and collaborate.

---

## How It Works

### Architecture

```
[Your Phone] ──E2EE──► [Your Server] ──E2EE──► [Other Phone]
```

- Messages are encrypted on your device before leaving
- The server relays encrypted blobs it cannot read
- Messages are never stored — delivery is real-time only
- If you are offline, the background service queues messages locally on your device

### Cryptography

| Layer | Algorithm | Purpose |
|---|---|---|
| Key exchange | Curve25519 (X25519) | Shared secret derivation |
| Message encryption | XChaCha20-Poly1305 | Authenticated encryption |
| Forward secrecy (1v1) | Double Ratchet | New key every message |
| Forward secrecy (group) | Sender Keys | Per-member ratchet |
| Authentication | RSA-2048 | Server auth signatures |
| Key fingerprint | HMAC-SHA256 | Key verification |

### Server

The server is a Node.js/Express/SQLite application. It stores:
- Member public keys (RSA + Curve25519)
- Channel metadata
- Join requests (48 hour TTL, then deleted)

It does **not** store:
- Message content (ever)
- Private keys (ever)
- Message history (ever)

**Server repository:** [https://github.com/malikasana/securechat-server](https://github.com/malikasana/securechat-server)

---

## Features

### What Works Right Now

- **Self-hosted server** — deploy your own Node.js server, you control everything
- **Founder key registration** — cryptographic proof of server ownership
- **Join with unanimous approval** — every existing member must approve a new joiner, one rejection blocks entry
- **Real-time 1v1 messaging** — direct encrypted messages between two members
- **Real-time group messaging** — encrypted group chat in the general channel
- **End-to-end encryption** — XChaCha20-Poly1305, Curve25519
- **Double Ratchet PFS** — 1v1 messages get a new key every single message
- **Sender Keys PFS** — group messages use per-sender ratcheting
- **Background service** — stays connected when app is closed, queues incoming messages
- **Message delivery on reopen** — messages received while app was closed appear when you reopen
- **Join request notifications** — founder receives join requests even when not in the app
- **PIN lock** — app locks with PIN, 3 wrong attempts wipes all data
- **Secure keyboard** — custom keyboard, no system keyboard can snoop input
- **Multi-server support** — connect to multiple servers from one app
- **Dark and light theme**
- **Zero phone number required** — no identity tied to your phone number

### What Is Not Fully Tested Yet

- **Background service message delivery** — works in testing but needs real-world two-device verification. The critical risk: if the background service misses a message while app is closed, that message is gone forever (server does not store messages)
- **Boot receiver** — background service should restart after phone reboot, partially verified
- **Group key distribution edge cases** — sender key distribution when members join mid-conversation

### Known Limitations

- Android only (iOS port planned)
- Debug build only (production signing planned)
- Server on Render.com free tier spins down after 15 minutes of inactivity — messages sent during spindown are lost. Private node (Raspberry Pi) deployment solves this
- No push notifications yet — app must be running or background service must be alive to receive
- Emulator testing unreliable — RSA timestamp validation fails on emulator due to clock drift. Use a real Android device
- Messages do not persist across app sessions — by design, but means history is lost on clear/wipe

---

## Vision & Roadmap

This app is built for a specific threat model: **you trust no one, including the server operator.** The goal is Signal-level security with full infrastructure ownership.

### Planned Features

- **Private node (Raspberry Pi)** — run your server on your own hardware at home, completely off the cloud. No Render, no AWS, no anyone. True air-gap capable deployment
- **Packet fragmentation + traffic padding** — disguise message sizes and timing to prevent traffic analysis
- **Duress PIN** — a second PIN that wipes the device when entered, for high-risk situations
- **Force PIN on first launch** — currently optional, will be mandatory
- **iOS port** — once Android is bulletproof
- **Production APK** — signed release build on Play Store or F-Droid
- **Push notifications** — privacy-preserving notifications without revealing content to notification provider
- **Multi-device support** — use the same identity on multiple devices
- **Key verification** — out-of-band fingerprint verification between users
- **Message expiry** — optional self-destructing messages
- **Tor/onion routing support** — for maximum anonymity

### The Long Vision

Every group of people who need private communication — journalists, activists, lawyers, families, businesses — should be able to run their own node. No company in the middle. No single server to attack or subpoena. A mesh of private nodes, each owned and controlled by its members.

---

## Getting Started

### Prerequisites

- Android device (API 21+, Android 5.0+)
- A deployed SecureChat server (see server repo below)
- OR use the public test server: `https://securechat-server-slwn.onrender.com` (note: free tier, may spin down)

### Install the App

1. Download the APK from the link above
2. On your Android device, go to **Settings → Security → Install unknown apps** and allow your browser or file manager
3. Open the downloaded APK and install
4. Launch SecureChat

### Deploy Your Own Server

See the full server documentation and deployment guide:
**[https://github.com/malikasana/securechat-server](https://github.com/malikasana/securechat-server)**

Quick version:
1. Fork or clone the server repo
2. Deploy to Render.com (free tier works for testing), Railway, or your own VPS/Raspberry Pi
3. Set the `FOUNDER_KEY` environment variable to a secret string you choose
4. Note your server URL

### Found a Server (You Are the Owner)

1. Open SecureChat → tap **+**
2. Select **FOUND A SERVER**
3. Enter your server URL (e.g. `https://your-server.onrender.com`)
4. Enter your display name
5. Enter your founder key (the secret you set in `FOUNDER_KEY` env var)
6. Tap **REGISTER AS FOUNDER**
7. RSA and Curve25519 keys are generated on your device — this takes 30-60 seconds
8. You are now the founder. Share the server URL with people you want to invite

### Join a Server (Someone Invited You)

1. Open SecureChat → tap **+**
2. Select **JOIN A SERVER**
3. Enter the server URL shared with you
4. Enter your display name
5. Tap **REQUEST TO JOIN**
6. Wait — the founder and all existing members must approve your request
7. Once approved, you are in

### Approving Join Requests (Founders/Members)

- A red badge appears on the server tile in the servers list when someone requests to join
- Tap the server to open it
- Tap the person-add icon in the top bar to see pending requests
- Approve or reject
- All existing members must approve for the joiner to be admitted

---

## Build From Source

### Requirements

- Flutter SDK 3.x
- Android Studio or VS Code with Flutter extension
- Android NDK (for native crypto)

### Clone and Run

```bash
git clone https://github.com/malikasana/securechat-client.git
cd securechat-client
flutter pub get
flutter run
```

> Run on a real Android device, not an emulator. The emulator has clock drift issues that break RSA authentication in the background service.

### Dependencies

Key packages used:

| Package | Purpose |
|---|---|
| `cryptography` | XChaCha20-Poly1305, Curve25519 |
| `pointycastle` | RSA-2048, ASN1 parsing |
| `web_socket_channel` | WebSocket client |
| `flutter_background_service` | Background message reception |
| `flutter_secure_storage` | PIN storage |
| `shared_preferences` | Server config, message queue |
| `vibration` | Message haptics |

---

## Security Audit

This app handles real cryptography and real private communication. **Community audit is welcome and encouraged.**

Areas that need eyes:

- `lib/crypto/double_ratchet.dart` — Double Ratchet implementation
- `lib/crypto/sender_key_ratchet.dart` — Sender Keys implementation
- `lib/crypto/e2ee_handler.dart` — XChaCha20 encryption/decryption
- `lib/crypto/rsa_handler.dart` — RSA signing and verification
- `lib/services/background_message_service.dart` — background isolate security
- `lib/services/storage_service.dart` — local data storage and PIN handling

Known areas of concern to audit:
- RSA timestamp window (currently 60 seconds) — replay attack surface
- SharedPreferences used for message queue — not encrypted at rest
- Background service auth token lifetime
- Key derivation in Double Ratchet

---

## Contributing

Contributions are very welcome. This is an early project and there is a lot to build.

### How to Contribute

1. Fork the repo
2. Create a branch: `git checkout -b feature/your-feature`
3. Make your changes
4. Test on a real Android device
5. Open a pull request with a clear description of what you changed and why

### What Is Needed

- **iOS developer** — port the app to iOS
- **Crypto audit** — review the Double Ratchet and Sender Keys implementations
- **Background service reliability** — improve message delivery when app is closed
- **UI/UX** — the app is functional but minimal
- **Testing** — automated tests, especially for crypto primitives
- **Documentation** — improve setup guides, protocol documentation
- **Private node setup guide** — Raspberry Pi deployment walkthrough

### Good First Issues

- Add message timestamps display in chat
- Add typing indicators
- Improve error messages
- Add connection status details
- Write unit tests for crypto functions

---

## Contact & Collaboration

If you want to collaborate, contribute, report a bug, or just talk about the project:

- **GitHub Issues** — bug reports, feature requests, questions: [https://github.com/malikasana/securechat-client/issues](https://github.com/malikasana/securechat-client/issues)
- **GitHub Discussions** — open-ended conversation, ideas, proposals
- **Pull Requests** — code contributions always welcome

If you are a security researcher and find a vulnerability, please open a private issue or contact via GitHub before public disclosure.

---

## Repository Structure

```
securechat-client/
├── lib/
│   ├── crypto/
│   │   ├── double_ratchet.dart      # Double Ratchet PFS for 1v1
│   │   ├── sender_key_ratchet.dart  # Sender Keys PFS for groups
│   │   ├── e2ee_handler.dart        # XChaCha20-Poly1305 encryption
│   │   └── rsa_handler.dart         # RSA-2048 signing/verification
│   ├── models/
│   │   ├── server.dart              # Server model
│   │   └── message.dart             # Message model
│   ├── screens/
│   │   ├── home_screen.dart         # Channel list, WebSocket owner
│   │   ├── chat_screen.dart         # Message UI, live delivery
│   │   ├── servers_screen.dart      # Server list, badge counts
│   │   ├── approval_screen.dart     # Approve/reject joiners
│   │   ├── waiting_screen.dart      # Pending approval polling
│   │   ├── add_server_screen.dart   # Found/join server flow
│   │   ├── settings_screen.dart     # PIN, wipe, leave server
│   │   └── lock_screen.dart         # PIN entry, 3-attempt wipe
│   ├── services/
│   │   ├── websocket_service.dart           # Foreground WebSocket
│   │   ├── storage_service.dart             # SharedPreferences wrapper
│   │   ├── background_message_service.dart  # Background isolate
│   │   ├── background_service_manager.dart  # App-to-isolate bridge
│   │   └── ratchet_storage.dart             # Ratchet state persistence
│   └── keyboard/
│       └── secure_keyboard.dart     # Custom keyboard widget
├── android/
│   └── app/src/main/kotlin/
│       ├── MainActivity.kt          # Notification channel setup
│       └── BootReceiver.kt          # Start service on boot
└── server/                          # See server repo
```

---

## License

MIT License — see [LICENSE](LICENSE)

You are free to use, modify, distribute, and build on this. If you build something with it, a mention or link back is appreciated but not required.

---

## Disclaimer

This software is provided as-is. It has not been independently security audited. Do not use it for life-critical communications until the codebase has been properly reviewed. The cryptographic primitives used are standard and well-established, but their implementation in this app may contain bugs.

Use at your own risk. Contributions that improve security are especially welcome.

---

*Built by [@malikasana](https://github.com/malikasana)*
