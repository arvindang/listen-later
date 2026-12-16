# Build plan

The app is called **Readio**. The repo keeps its working title, `listen-later`. Evidence for the choices
here is in [RESEARCH.md](RESEARCH.md).

## The app

Share a URL from anywhere. It becomes a clean article you can read, or listen to in a queue that
plays from one piece to the next without a pause. Feeds you follow flow into the same place, and any
article can also go to your own private podcast feed. It syncs over your own iCloud, with no account.

iPhone and iPad, iOS 27+, SwiftUI, English only. Tested on iPhone Air and the current iPad simulator.

## Decisions

| Area | Choice | Why |
|---|---|---|
| Standard voice | Phonon 31m, rendered on the phone | No cost per listen, licensed for commercial use, ranked above Kokoro and GPT-Realtime-2 in blind votes |
| App size | Voice is downloaded on first listen (96 MB zip), not shipped in the app | Keeps the App Store download small |
| Premium voice | Simba 3.2 or 3.5 through our Worker, for subscribers | Near the top of the rankings at $0.60 to $0.90 an hour |
| OpenAI Realtime | "Talk about this article", not the narrator | Built for conversation. $1.44+ an hour is too much for unlimited narration |
| Playback | Render ahead to files, clean the joins, then play | No waiting between chunks; instant speed changes; safe with the phone locked |
| Server | One Cloudflare Worker with R2 and D1. No Hetzner | The phone does the heavy work |
| Storage and sync | SwiftData with a private CloudKit database | Least code. `CKSyncEngine`, which I've used before, is the fallback |
| Business model | Free weekly listening, then a subscription through the App Store | See Pricing |

## How it works

```
Share sheet ─► Inbox ─► Extract ─► Article ─► Reader
RSS feeds ────────────────┘          │
                                     └─► Script ─► Render ─► Clean up ─► Audio file ─► Player
                                                                             │
                                                       (optional) upload ────┴─► R2 ─► Podcast feed
```

**Saving.** The share extension writes a small file to a shared inbox and closes. The app does the
work. From Safari it also captures the loaded page, so articles you are logged in to read come
through in full. Other apps hand over only a URL.

**Extracting.** Try in order until one gives a good result:
1. The page captured from Safari
2. A plain fetch, parsed by Readability
3. A hidden `WebPage` that runs the site's JavaScript, then Readability

If all three fail, keep the link and offer "Open original". The result is stored as blocks
(heading, paragraph, quote, list, image, code), which drive both the reader and the narration.

**Narrating.** Blocks become a script that skips code and tables, and says so. The script also
rewrites dotted abbreviations and decimals ("U.S.", "10.9%", "$8.08") into words. Phonon treats those
dots as sentence endings in long sentences and garbles what follows; rewriting them fixed every case in
the first samples. Each sentence is a
segment with its own audio, so we can highlight the sentence being read and tap any sentence to
jump there. Every voice sits behind one protocol:

```swift
protocol Narrator: Sendable {
    func render(_ segment: ScriptSegment, voice: VoiceID) async throws -> RenderedAudio
}
```

**Syncing.** Articles, queue order, positions, highlights and feeds sync. Audio stays on each device.
Only the app syncs, never the extension.

## No pauses

Murmur asks for one chunk at a time, starts playing after 250 ms of audio, and only requests the next
chunk once the last one has fully arrived. Whenever the network is slower than the voice, playback
runs dry. (This comes from reading the code; I have not reproduced it.)

Here, generating and playing are separate:

1. **Start on save.** An article begins rendering when it arrives or is queued. The maker measures
   12 to 22 times faster than playback on an iPhone 16 Pro, so a 20-minute article should take 1 to 2
   minutes.
2. **Keep a cushion.** If you press play immediately, wait for a few seconds of audio, then play while
   the rest renders far ahead.
3. **Next article ready.** The next two in the queue are always rendered.
4. **Scheduled playback.** `AVAudioEngine` queues files sample-accurately, so joins have no gap.
5. **Cloud voices render in parallel**, several chunks at once, put back in order.

**Clean-up pass**, plain signal processing on the phone:
- Trim silence from both ends of every segment, then add back a fixed pause: short after a sentence,
  longer after a paragraph or heading
- Cap any pause inside a sentence
- A few milliseconds of crossfade at each join, so there are no clicks
- Even out loudness across segments and articles
- A "Shorten silences" switch for tighter listening

Pauses between sentences are kept on purpose. With none at all, speech sounds rushed and is harder to
follow. The exact lengths get tuned by ear in milestone 0.

## Where the pipeline runs

Text clean-up, sentence split, render, silence clean-up, loudness, audio file. It lives in `ListenKit`,
a Swift package with a command-line tool (`listen-render`) and the `Readio` iPhone test app on top. It can run in two places:

1. **On the phone, first.** No cost, works offline, private.
2. **On Cloudflare, only when the phone can't do it**, such as saves from ChatGPT or feeds that should
   reach the podcast app overnight. A Worker takes the request, a queue holds it, a Container runs Phonon
   and the same steps, and R2 stores the file. A plain Worker can't run the voice: it has 128 MB of memory.

Both use the same list of test sentences, so "U.S." and "10.9%" are read the same way everywhere.

## Player

Listen first. The main screen is modelled on Apple Music's lyrics view: the phrase being read is large and
white and fills word by word, the rest of its sentence is dimmed, and everything further away fades and
blurs. Scrolling makes all the text legible; after four seconds it returns to the voice. Tapping a phrase
plays from there. iPad in landscape puts artwork and controls on the left and text on the right.

Phonon doesn't report when each word is spoken, so `WordTiming` estimates it from spelling and pins it to
the pauses in the audio. Checked against Whisper on three articles, words land about 0.1 s off (median),
and 92 to 96% are within 0.3 s.

Artwork and colours come from the article's lead image, or from its title if there isn't one.

Home, Queue and the mini player follow Apple Podcasts.

**Widgets.** Up Next comes in small, medium, large and (iPad) extra large; the Lock Screen has circular, rectangular and
inline. They show what's playing, then what you started, the queue, and the newest unplayed articles. Widgets can't open the
library, so the app writes a short `Shelf` and cover thumbnails to the App Group. Play buttons run in the app, in the
background, without opening it.

**Posts on X.** Posts, long posts and X Articles come through in full without signing in, from X's embed data and its
public page. Neither is a documented API, so this can break. A short post with a link saves the linked article
instead. Threads bring in only the shared post.

## Podcast feed

Each person can turn on a private feed address for Apple Podcasts, Overcast and so on. "Send to
podcast" uploads the audio the phone already made to R2, and the Worker serves the feed. No account,
no rendering cost, and about 29 MB stored per hour of audio.

**Listen Later's API is not a fit as our engine.** It accepts submissions and reports their status,
but never returns the audio or a feed link. Apps with many users also need their approval. A "Send to
Listen Later" button for existing customers is possible later, if they agree.

## ChatGPT and Claude

Our server can't read someone's private iCloud data, so assistants don't read the library. Each person
gets a private MCP address; the assistant leaves requests (add an article, follow a feed) in an inbox on
the Worker, and the app picks them up. Reading the queue comes later, through a snapshot the app pushes,
behind its own switch. Details in [MCP.md](MCP.md).

## Pricing

Starting point, to test:

| | Free | Subscriber, $3.99 a month |
|---|---|---|
| Save, read, sync, feeds | Unlimited | Unlimited |
| Standard voice | 30 minutes a week | Unlimited |
| Premium voice | One sample article | 3 hours a month |
| Podcast feed | No | Yes |

We keep about $3.39 of $3.99 at Apple's 15% rate. Three premium hours cost at most $1.80 with Simba
3.2 or $2.70 with 3.5, so a heavy user still leaves $0.69 to $1.59. Free users cost close to nothing,
because their phone does the rendering. Offline voice and no account are also selling points.

## Data model

CloudKit needs every field optional or defaulted and allows no unique constraints, so duplicates are
merged by canonical URL.

- **SavedArticle**: link, source, title, author, site, excerpt, publishedAt, savedAt, text, image, duration, resume
  position, playedAt, finishedAt, queueOrder. The queue is a number on the article, not a separate type, so the same
  article can't be queued twice. Still to add: favorites, summary, tags
- **Feed**: url, title, siteURL, autoQueue, lastFetchedAt, etag
- **Highlight**: article, block and text range, note, createdAt
- **AudioAsset** (local store, not synced): articleID, segment, voice, file, duration

## Milestones

### 0. Pick the voice
- [x] Render three articles with Phonon, with a first version of the clean-up pass (`samples/`)
- [ ] You listen to Phonon and pick a voice
- [ ] If needed, render the same articles with Simba 3.2, Simba 3.5 and OpenAI Realtime mini
- [ ] Transcribe the OpenAI samples and compare with the text, to see if it changes any words
- [ ] Run the clean-up pass and tune the pauses
- [ ] You listen blind and rank them
- [x] Build the test app. On this Mac: 47x real time on the Neural Engine, 41x on the CPU, no stalls across
      three articles at 3x speed, 216 MB installed, about 165 to 350 MB of memory in use
- [ ] Run it on your iPhone Air: speed, heat, memory, and one hour with the screen locked

**Gate:** if Phonon isn't good enough to enjoy, the standard voice moves to the cloud. The free tier
and pricing then need rethinking.

### 1. Save, read, listen
- [x] Project, app, and share extension
- [x] Extraction. Test any link with `swift run --package-path ListenKit article-import -v <link>`
- [ ] Reader: type size, font, line width, light, sepia and dark
- [ ] Narration with render-ahead, clean-up and a system voice as fallback
- [x] Speed, skip 15 seconds, sentence highlight, tap to jump, lock screen controls, resume

**Done when** you can share an article from Safari and hear it on a walk, phone locked, with no pause.

### 2. The queue
- [x] Play Next, Play Last, reorder, auto-advance
- [x] Next two articles rendered ahead, with a storage limit
- [x] Mini player
- [x] Home Screen and Lock Screen widgets
- [ ] Sleep timer, headphone controls

**Done when** three articles play back to back with the phone locked and no gaps or stalls.

### 3. iCloud and iPad
- [ ] CloudKit sync, duplicate merging, position conflicts (latest wins). Built; still to test on two devices ([checks](DEVICE-CHECKS.md))
- [ ] iPad split view and keyboard shortcuts

**Done when** you can stop on iPhone and carry on at the same sentence on iPad. The final sync check
needs a second real device, not the simulator.

### 4. Feeds
- [x] Add by URL or site address, OPML import, background refresh
- [x] Separate inbox, so feeds don't bury what you saved
- [x] Full-text extraction for truncated feeds; per-feed "add to queue automatically"

### 5. Launch
- [ ] Worker with R2 and D1: podcast feed, premium voice, usage limits
- [ ] StoreKit subscription and the free weekly allowance
- [ ] Permission screen before any article text goes to an outside voice service (App Store rule 5.1.2)
- [x] Name, and an archive on every push to `main`
- [ ] Icon, privacy policy, signed builds to TestFlight, then App Store

### 6. After launch
- [ ] "Talk about this article" with OpenAI Realtime
- [ ] AI assistants through MCP: inbox for adding articles and feeds ([MCP.md](MCP.md)), then queue snapshots
- [ ] Auto-tag articles and feeds: try Apple's model, then Desert Ant's Gist
- [ ] Summaries from Apple's models, search, highlights, Siri and Shortcuts

## Not in the first version

Newsletters by email, YouTube and podcast transcripts, PDFs, Mac app, CarPlay, importing your Matter
library, other languages.

## Risks

| Risk | Response |
|---|---|
| Phonon isn't lovely over a whole article | Milestone 0 answers this first |
| Rendering stalls with the phone locked on iOS 27 | Render ahead. The package also has a CPU mode, which may avoid the Neural Engine restriction. Test in milestone 0 |
| Cloud costs grow faster than revenue | Standard voice stays on the phone; premium hours are capped |
| Copyright complaints | Audio and feeds stay private to each person; nothing is shared between users |
| Some sites won't parse | Safari capture, then the `WebPage` fallback, then the original page |
| SwiftData sync is hard to debug | Switch to `CKSyncEngine` |

## Open question

**Name.** Readio, chosen 16 December 2026. Other App Store apps already use it, including two that read text
aloud, and store names must be unique, so the listing needs a longer name. Do a trademark check before launch.
