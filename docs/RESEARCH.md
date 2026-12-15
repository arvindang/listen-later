# Research

Checked 2026-12-15. "Vendor claim" means the maker's own number, not independently tested.

## 1. What's already out there

No app I checked meets every requirement.

| App | Cost | Sync without an account | Share sheet | Voices | Queue | RSS |
|---|---|---|---|---|---|---|
| [Matter](https://apps.apple.com/us/app/matter-reading-app/id1501592184) | $7.99/mo or $79.99/yr in the app; [site](https://www.getmatter.com) says $5/mo billed annually | No, account | Yes | Natural voices; HD is Premium | Yes | Yes, probably Premium (listing conflicts) |
| [Speech Central](https://apps.apple.com/us/app/speech-central-voice-reader/id1127349155) | Free, $9.99 once for Pro | Syncs; method not stated | Imports from Safari and other apps | System, offline neural, or your own cloud keys (OpenAI-compatible, Azure, Google) | Playlists | Yes |
| [GoodLinks](https://goodlinks.app) | $9.99 once, includes 1 year of feature upgrades | Yes, iCloud | Yes | None mentioned | None mentioned | None mentioned |
| [Flyleaf](https://apps.apple.com/us/app/flyleaf-read-later/id6475200381) | Free; optional $2/mo or $17/yr | Yes, iCloud | Yes | Not found in listing | Article queue | No |
| [NetNewsWire](https://netnewswire.com) | Free, open source | Yes, iCloud | No save-in | None | None | Yes |
| [ElevenReader](https://elevenreader.io) | Free for 10 h/mo, then $11/mo or $99/yr | No, sign-up | Yes | ElevenLabs | Not described | Not described |
| [Cubox](https://apps.apple.com/app/id1113361350) | Subscription | No, account | Yes | Yes, on AI credits | Not shown | Not shown |
| [Omnivore](https://github.com/omnivore-app/omnivore) | Free, AGPL-3.0 | Self-hosted server only | Yes | Yes on iOS | Not checked | Yes |

**Speech Central is the closest.** It is worth trying for a day before building: $9.99 once, RSS,
playlists, your own API keys. The likely gap is how it looks and feels, which I could not judge
from a listing.

Omnivore's iOS code is useful to read, but AGPL-3.0 means we should not copy from it.

## 2. Voices

Updated later on 2026-12-15. This replaces the first version, which overstated Phonon's size, missed
better value cloud voices, and was too negative about OpenAI's Realtime models.

Quality is the [Artificial Analysis](https://artificialanalysis.ai/text-to-speech/leaderboard) blind-vote
score (higher is better, 110 models, range about 826 to 1355). It does not tell us how a voice holds up
over a 20-minute article. Cost per hour assumes 60,000 characters, or 72,000 audio tokens for
OpenAI.

| Voice | Score | Cost per hour | Free tier cost, 30 min/week | Notes |
|---|---|---|---|---|
| [Simba 3.5](https://speechify.ai/pricing) (Speechify) | 1296 | $0.90 ($0.60 at Scale tier) | $1.95 a month | Commercial use allowed on paid plans |
| Gemini 3.8 Flash | 1286 | $1.62 from Jan 1 | $3.51 | Preview |
| Simba 3.2 (Speechify, English) | 1257 | $0.60 ($0.36 at Scale tier) | $1.30 | Best value cloud voice found |
| tts-1-hd (OpenAI) | 1109 | Ends Jan 6 | | For reference |
| **[Phonon 31m](https://huggingface.co/gradium/phonon-31m-en)** | 1104 | **$0 on the phone** | **$0** | Apache-2.0, English |
| GPT-Realtime-2 (OpenAI) | 1069 | $4.61+ (2.1 list price) | $9.98+ | 2.1 and 2.1-mini are not ranked |
| GPT-Realtime-2.1-mini | Not ranked | $1.44+ | $3.12+ | Audio output only; instructions and text add more |
| Kokoro ([DeepInfra](https://deepinfra.com/hexgrad/Kokoro-82M)) | 1059 | $0.06 | $0.13 | Cheapest hosted |
| Aura-2 ([on Cloudflare](https://developers.cloudflare.com/workers-ai/platform/pricing/)) | Not found | $1.80 | $3.90 | |
| MeloTTS (on Cloudflare) | Not found | $0.01 | $0.03 | Cheap; quality not checked |

### Phonon on iPhone

From the maker's [Swift guide](https://github.com/gradium-ai/xn-ptts/blob/main/ios/PhononTTS/README.md)
and [README](https://github.com/gradium-ai/xn-ptts). Vendor claims, not tested by us.

- Official Swift package, iOS 18+, so we no longer need FluidAudio
- iPhone 16 Pro: the guide says 12x faster than playback, the README table says 22x
- About 95 MB of memory while speaking
- Model download: 96 MB zip (v0.9.0). Installed size is about twice the unzipped folder
- Supports downloading the model after install, with resume and checksums
- Smaller models (11.5 to 22 MB) came out today, but their licence forbids commercial use. So do the
  other languages. Only 31m English is free to sell with

### OpenAI Realtime

- The TTS models shut down January 6, 2027 ([deprecations](https://developers.openai.com/api/docs/deprecations)).
  Murmur hardcodes one of them, so its OpenAI voice will stop working
- OpenAI support says no mode guarantees word-for-word reading
  ([thread](https://community.openai.com/t/tts-shutdown-email-tts-1-gpt-4o-mini-tts-jan-6-2027-isnt-on-the-deprecations-page/1402731))
- But one project got [14 of 14 texts and 18 of 18 adversarial reruns verbatim](https://github.com/mindroom-ai/mindroom/pull/3356)
  by instructing the model to act as a speech engine. Those were short texts, not articles
- So it can probably narrate. It costs more and its ranked sibling scores lower than Phonon

### Cloudflare or a server

- If the phone renders, a Worker with R2 is enough: feed, limits, and a proxy for the premium voice
- If we ever need to render without the phone, Phonon has an official CPU Docker image that could run
  on [Cloudflare Containers](https://developers.cloudflare.com/containers/pricing/). At 5x to 20x
  real time that is roughly $0.004 to $0.03 per hour of audio. Speed there is not measured
- No case for a Hetzner box

### Listen Later

[API docs](https://www.listenlater.net/developers/), read in full.

- Accepts a URL, text, HTML, PDF, images or email. Returns an ID and a status: queued, processing,
  completed or failed
- Never returns audio, a download link or the feed address. The docs say so explicitly
- OAuth only. The self-service client is for tools on the account owner's own computer. A product for
  many users needs a separately registered client, by contacting them
- 10 submissions a minute
- [Pricing](https://www.listenlater.net/pricing): no subscription, $2 free credit, then about $1.05 an
  hour for Economy, $2.25 Premium, $3.45 Premium HD (my estimate at 60,000 characters plus text clean-up)
- They already have an [iPhone and iPad app](https://apps.apple.com/us/app/listen-later-text-to-podcast/id6763804820),
  a ChatGPT plugin, a Claude plugin and browser extensions. Their app sends content to a podcast app; its
  listing describes no reader or built-in player. That is the space we fill

### Desert Ant Labs

[Small on-device models](https://desertant.com/), one job each. Swift SDK, iOS 18+. No text to speech.

- **Gist**: sorts an article into 36 topics. 15 MB for English. Useful for feeds and auto-tagging
- **Align** (0.7 MB): tightens word timings that Apple's transcriber produces. Useful if we want
  word-by-word highlighting; sentence highlighting doesn't need it
- **Title**: titles and descriptions. Apple's built-in model can likely do this without a download
- [Terms](https://license.desertant.com/terms) (licence v1.3, Dec 15): free for 100,000 devices a month,
  then unpublished pricing. Production needs an API key, a visible credit, and a privacy notice about the
  licence check each device makes. Source-available, not open source. They can change the free tier with 30 days' notice

### ChatGPT plugin

[Submission](https://developers.openai.com/plugins/deploy/submission) needs a public HTTPS MCP server,
domain verification, a verified developer identity, and
[OAuth 2.1](https://developers.openai.com/plugins/build/auth) for private user data.

## 3. What Apple gives us on iOS 27

Checked against the installed iOS 27.1 SDK where marked (SDK).

| Need | API | Verdict |
|---|---|---|
| Speech from Foundation Models | None | Text and image in, text out. No audio |
| Siri's new voices | No sign of third-party access | Don't plan on them |
| Render system voices to audio with word timing | `AVSpeechSynthesizer.write(_:toBufferCallback:toMarkerCallback:)` (SDK) | Use |
| Summaries and tags | `SystemLanguageModel`: free, on-device, [8,192-token context](https://developer.apple.com/videos/play/wwdc2026/241/) | Good for short articles |
| Long articles | `PrivateCloudComputeLanguageModel` (SDK): 32,000-token context, no API cost, daily quota | Needs an entitlement. Apple's [iOS guide](https://developer.apple.com/wwdc26/guides/ios/) also requires Small Business Program enrollment |
| Load JavaScript-heavy pages | `WebPage` with `callJavaScript`, iOS 26+ (SDK) | Use as the parser fallback |
| Neural voices while backgrounded | Neural Engine use in the background needs the [`continued-processing.inference`](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.inference) entitlement on iOS 27, per FluidAudio | Render ahead so playback never depends on it |

## 4. What you already have

| From | Reuse |
|---|---|
| `murmer` (MIT) | `SpeechTextChunker`, the Readability extractor, Keychain helper, system voice engine. Not its streaming playback, which is what pauses |
| An earlier iCloud app | `CloudSync.swift`, a working `CKSyncEngine` setup, as the fallback if SwiftData sync misbehaves |
| Earlier iOS apps | XcodeGen `project.yml` layout, signing setup |

Dependencies to add: [Phonon's Swift package](https://github.com/gradium-ai/xn-ptts) (MIT or
Apache-2.0, v0.9.0 released Dec 15), [FeedKit](https://github.com/nmdias/FeedKit) (MIT, active), and
[swift-readability](https://github.com/lake-of-fire/swift-readability) (BSD-3, active but only 13
stars, so pin a commit).

## Not verified

- How any of these voices sound. That is milestone 0.
- Speed, heat and background behaviour of Phonon on your iPhone Air.
- How much Phonon's compiled code adds to the app itself.
- Whether OpenAI Realtime stays word for word across a full article.
- Whether your developer account can get the two entitlements above.
- Readeck (its site blocked the check).
