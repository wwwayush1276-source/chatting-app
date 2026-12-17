# Secure Chat (`chat_app`)

End-to-end encrypted real-time chat application built with **Flutter (Android + Web)**, **Supabase (Auth, PostgreSQL, Realtime, Storage, Edge Functions)**, **`libsignal_protocol_dart`**, and **Firebase Cloud Messaging (FCM)**.

---

## Core Security Architecture

| Layer | Design |
| --- | --- |
| **1-to-1 E2EE** | Signal Protocol X3DH + Double Ratchet (`libsignal_protocol_dart`), encrypted per recipient device (`message_ciphertexts`) plus sender's other devices |
| **Group E2EE** | Signal Sender Keys distributed over pairwise 1-to-1 Double Ratchet sessions; `sender_key_epoch` rotates automatically via trigger whenever a member leaves or is removed |
| **Encrypted Media** | Client-side 256-bit `AES-GCM` + `SHA-256` integrity verification (`cryptography`); `.bin` ciphertext stored in private `chat-media` bucket; key/hash/metadata travel only inside Signal envelopes |
| **On-Device Key & Cache Storage** | Private keys, ratchet sessions, sender keys, local message cache, and offline outbox use `flutter_secure_storage` (Android Keystore AES-GCM; WebCrypto AES-GCM + IndexedDB) scoped strictly by `userId` |
| **Zero-Plaintext Push** | `send-push` Edge Function validates `PUSH_WEBHOOK_SECRET` in constant time and sends `{ type, conversation_id, message_id }` only — never message text or sender preview |
| **Access Controls (RLS)** | Every table and Storage bucket enables `ROW LEVEL SECURITY`; `claim_prekey_bundle` atomically consumes one-time prekeys; `user_blocks` enforces `RESTRICTIVE` insert policies on 1-to-1 messages |
| **Identity Verification** | 60-digit Signal Safety Numbers (`NumericFingerprintGenerator(5200)`), local key pinning, change warnings, and outbound encryption block on unconfirmed key changes |

---

## Project Structure

```text
chat_app/
├── .env.example
├── lib/
│   ├── main.dart, app.dart
│   ├── core/config/env.dart               # Rejects service_role JWTs & non-local HTTP
│   ├── core/supabase/supabase_client.dart # PKCE auth bootstrap
│   ├── core/theme/theme_controller.dart   # System/Light/Dark persistence
│   └── features/
│       ├── auth/                          # Auth, verification, recovery, HomeScreen
│       ├── profile/                       # Unique username search, bio, private avatars
│       ├── crypto/                        # Signal store, DeviceKeyService, Safety Numbers
│       ├── devices/                       # Active device list, revocation, Web limits notice
│       ├── conversations/                 # Direct chats, groups, admin roles, rotation
│       ├── chat/                          # Real-time E2EE chat, cache, offline outbox, search
│       ├── media/                         # AES-256-GCM attachments, previews, size limits
│       ├── presence/                      # Online presence & last seen privacy
│       ├── notifications/                 # FCM wake-up & foreground sync
│       └── settings/                      # Theme, privacy switches, block, report, delete account
├── supabase/
│   ├── migrations/0001..0010_*.sql        # Ordered idempotent schema & RLS migrations
│   └── functions/
│       ├── send-push/index.ts             # Zero-plaintext FCM wake-up webhook
│       └── delete-account/index.ts        # JWT-verified cascading account deletion
├── test/                                  # Unit, crypto, UI, and security regression tests
└── web/                                   # Web entry & zero-plaintext SW push handler
```

---

## Database & Storage Setup (Supabase)

1. Open your Supabase project **SQL Editor** and run every migration in order from `chat_app/supabase/migrations/`:
   - `0001_profiles_and_auth.sql`
   - `0002_profiles_bio_avatars_search.sql`
   - `0003_devices_and_prekeys.sql`
   - `0004_conversations_and_messages.sql`
   - `0005_receipts_presence_and_unread.sql`
   - `0006_group_chats_and_sender_key_rotation.sql`
   - `0007_encrypted_attachments_and_storage_rls.sql`
   - `0008_device_push_tokens.sql`
   - `0009_privacy_blocks_reports_delete_account.sql`
   - `0010_security_hardening_rls.sql`

2. Configure **Authentication**:
   - Enable Email confirmations (`Auth -> Providers -> Email`).
   - Add redirect URLs (`http://localhost:*`, your deployed HTTPS Web origin, and `com.securechat.app://login-callback` for Android) in `Auth -> URL Configuration`.

3. Deploy **Supabase Edge Functions** and configure secrets in Supabase (never put service secrets into Flutter `.env`):
   - `delete-account`: uses `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`.
   - `send-push`: uses `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `PUSH_WEBHOOK_SECRET`, `FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`, and `FCM_PRIVATE_KEY`.
   - Create a Database Webhook in Supabase on `public.message_ciphertexts` `INSERT` calling `send-push` with header `x-webhook-secret: <PUSH_WEBHOOK_SECRET>`.

---

## Environment Configuration

Copy `.env.example` to `.env` inside `chat_app/` (or supply `--dart-define` values at build time):

```env
SUPABASE_URL=https://<your-project-ref>.supabase.co
SUPABASE_ANON_KEY=<your-publishable-or-anon-key>
AUTH_REDIRECT_URL=com.securechat.app://login-callback

# Optional Firebase Cloud Messaging settings
FIREBASE_API_KEY=
FIREBASE_APP_ID=
FIREBASE_MESSAGING_SENDER_ID=
FIREBASE_PROJECT_ID=
FIREBASE_VAPID_KEY=
```

> **Security Note:** Never place `SUPABASE_SERVICE_ROLE_KEY`, `sb_secret_*`, a JWT with `"role": "service_role"`, or `FCM_PRIVATE_KEY` in `chat_app/.env` or `--dart-define`. `AppEnv` actively detects and blocks startup if any secret key leak or insecure remote `http://` URL is configured.

---

## Web Storage Caveats

On Flutter Web:
- Signal private keys and message caches are stored per browser origin using WebCrypto AES-GCM wrapping + IndexedDB (`flutter_secure_storage`).
- Clearing browser site data, using Incognito/Private mode, or switching browsers permanently erases local Signal private keys; logging in again registers a new browser device keypair and triggers a **key change warning** on peer devices until re-verified.
- WebCrypto requires a secure context (**HTTPS** or `http://localhost`).

---

## Running & Testing

```bash
cd chat_app
flutter pub get
flutter analyze
flutter test
flutter build web
```

To run locally in Chrome with a real Supabase `.env`:

```bash
flutter run -d chrome
```
