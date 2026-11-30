# Deckhand privacy policy

_Last updated: November 30, 2026_

Deckhand does not collect any data. There is no Deckhand account, no Deckhand server, no analytics and no tracking.

**What stays on your iPhone**
- Server addresses, SSH keys, passwords, API keys and connection tokens are stored on your device, secrets in the
  iOS Keychain. They are never sent to us.
- If you show a server in the Files app, its login is also kept in a Keychain area shared only with Deckhand's own
  Files app extension, on this device only. Turning the server off there removes it.
- Tasks and conversations are stored on your device.
- If you install Deckhand on your Apple Watch, running tasks (title, server name and the current step or command
  waiting for approval) are sent from your iPhone to your paired watch, nowhere else.
- Voice input (optional) runs entirely on your device with an OpenAI Whisper model you choose to download.
  Audio never leaves your iPhone.

**Where data goes when you use a feature**
- To **your own servers**, over SSH, when you connect to them.
- To **the AI provider you configured** (for example Anthropic, OpenAI or OpenRouter) when you use the agent with
  your own key: your messages and the output of the tools the agent runs are sent to that provider under its terms.
- To **the services you connect** (MCP servers such as GitHub), directly from your device or your server.
- When you use Codex or Claude Code, they run **on your server** under your own account with OpenAI or Anthropic.
- **Push notifications (optional, off by default)**: if you turn on *Push from the server*, your server sends the
  title of a finished task — and, with login alerts, the user name and address of an SSH login — to the ntfy topic you
  chose (ntfy.sh or your own ntfy server).
- **Country lookups**: to show where blocked or unexpected logins come from, the *addresses of those logins* (not
  yours) are looked up at ipwho.is.
- **Lookups you start**: a DNS check in *Network tools* asks Cloudflare's public resolver (cloudflare-dns.com) for
  the name you typed, from your device. Your server looks up its own public address at api.ipify.org when you set up a
  domain, and the expiry date of your domains at rdap.org (the public domain registry lookup).
- **Sign-in pages** for Claude Code, Codex and GitHub open in Apple's secure sign-in sheet; Deckhand never sees your
  password there.

**Children** — Deckhand is a developer tool and is not directed at children.

**Responsible** — Riad Eita, Murtzaner Ring 55, 12681 Berlin, Germany · riad.eita@icloud.com
([legal notice](legal-notice.md)).

**Your rights** — Deckhand's developer holds no personal data about you. For data you send to your AI provider, your
servers or the services you connect, those providers are responsible; contact them directly. You can also complain to a
data protection authority.

**Contact** — Questions: riad.eita@icloud.com, or open an issue at https://github.com/Riyad-Eita/deckhand/issues

---

# Datenschutzerklärung (Deutsch)

Deckhand erhebt keine Daten. Es gibt kein Deckhand-Konto, keinen Deckhand-Server, keine Analyse und kein Tracking.

- Serveradressen, SSH-Schlüssel, Passwörter, API-Schlüssel und Tokens bleiben auf deinem iPhone (Geheimnisse im
  iOS-Schlüsselbund) und werden nie an uns übertragen.
- Aufgaben und Verläufe werden auf deinem Gerät gespeichert.
- Spracheingabe (optional) läuft vollständig auf dem Gerät; Audio verlässt dein iPhone nicht.
- Daten gehen nur dorthin, wo du sie hinschickst: an deine eigenen Server (SSH), an den von dir eingerichteten
  KI-Anbieter, an von dir verbundene Dienste (MCP) und – bei Codex/Claude Code – an deinen Server und dein Konto dort.
- Nachschlagen, das du auslöst: DNS-Abfragen in den Netzwerk-Werkzeugen gehen an Cloudflare (cloudflare-dns.com);
  dein Server fragt seine öffentliche Adresse bei api.ipify.org und Ablaufdaten deiner Domains bei rdap.org ab.

Verantwortlich: Riad Eita, Murtzaner Ring 55, 12681 Berlin, Deutschland · riad.eita@icloud.com ([Impressum](legal-notice.md)).
Der Entwickler speichert keine personenbezogenen Daten über dich; für Daten, die du an deinen KI-Anbieter, deine Server
oder verbundene Dienste schickst, sind diese verantwortlich. Du kannst dich bei einer Datenschutz-Aufsichtsbehörde
beschweren.

Kontakt: riad.eita@icloud.com oder https://github.com/Riyad-Eita/deckhand/issues
