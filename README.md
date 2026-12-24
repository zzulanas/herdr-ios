# Herdr for iOS (unofficial)

A native iPhone and iPad client for [herdr](https://herdr.dev). See which of your coding agents need you, read and answer them, and open their live terminals. It connects over plain SSH to the `herdr-core` already running on your machine.

<p>
<img src="docs/demo.gif" width="300" alt="Demo: agents by attention, an agent's Chat, a space, starting an agent, and a 'needs you' notification" />
<img src="docs/screenshots/notification.png" width="300" alt="A time-sensitive notification: OAuth needs you, with the agent's question and options" />
</p>
<p><a href="docs/demo.mp4">Full demo video (MP4, 53 s)</a> · demo data, recorded in the iOS simulator</p>

<p>
<img src="docs/screenshots/home-dark.png" width="240" alt="Home: agents grouped by Needs you, Working and Idle, then spaces" />
<img src="docs/screenshots/chat-dark.png" width="240" alt="Chat: an agent's conversation as native messages, with folded work and a table" />
<img src="docs/screenshots/new-dark.png" width="240" alt="New agent: pick a program, a space and an optional first task" />
</p>
<p>
<img src="docs/screenshots/home-light.png" width="240" alt="Home in light mode" />
<img src="docs/screenshots/chat-light.png" width="240" alt="Chat in light mode" />
</p>

## What it does

- **Agents, sorted by who needs you.** Every agent on the machine is grouped as Needs you, Working, Done or Idle, using herdr's own status words and "done while you weren't looking" rule. Sub-agents nest under their parent.
- **Spaces and tabs.** The same spaces, tabs and panes as the desktop app, read live from the core's `herdr-app` layout document. Changes you make on one screen show up on the other.
- **Chat** (Claude Code). An agent's conversation as native messages instead of a terminal:
  - prompts appear as bubbles, replies as formatted text with tables;
  - finished turns fold behind "Worked for 5m 18s · 12 steps";
  - each tool call is one tappable line;
  - a blocked agent's dialog becomes buttons.
- **Terminal.** The real terminal (SwiftTerm), mirroring the desktop size by default with pinch-to-zoom. A "Fit to phone" toggle resizes it to the phone instead. A glass key bar adds esc, ctrl, arrows and ^C, and a compose box sends whole prompts.
- **New agents.** Start Claude Code, Codex, a shell or any program from herdr's list, in an existing space or a new folder, with an optional first task.
- **Notifications.** Get "OAuth needs you" (with the agent's question and options) or "Refactor finished", even when the app is closed; tap to open that agent, on whichever of your machines it runs. Your machine sends them straight to Apple, with no relay in between.
- **Mods.** Your own herdr mods run on the phone. A small JavaScriptCore host implements the `herdr`, `gpui-kit` and `gpui-base` APIs they use and draws their element trees in SwiftUI. Their `exec` calls run on the box.
- **herdr's look.** It uses the Graphite and Paper themes, Geist and JetBrains Mono, and herdr's status marks, with iOS 26 Liquid Glass on the chrome only.

## How it connects

The app opens an SSH exec channel to your machine and runs `herdr-core connect`. That's the same framed JSON-RPC stream the desktop app uses for remote machines (`ssh box hc connect`). Nothing else needs to be installed on the machine, and no server or relay is involved.

- **Login:** the app generates an Ed25519 key in the Keychain. Add its public key to the box's `~/.ssh/authorized_keys`; onboarding shows a copyable one-liner. A password or a pasted private key also works.
- **Addresses:** a machine can have a second address, for example one at home and one over Tailscale. Herdr uses whichever answers.
- **Host key:** the box's host key is pinned on the first connect, once herdr-core has answered. It has to show the same key at every address. If you log in with a password, Herdr shows you the key's fingerprint first and sends the password only after you tap Trust.
- **Network:** the box has to be reachable from the phone, for example over Tailscale.
- **Chat:** reads Claude Code's transcript on the box with a short read-only `python3` script, run through the core's `machine.exec`. It finds the session from the terminal's process tree via `~/.claude/sessions`. It reads only the tail of the transcript, then new bytes, so large transcripts stay cheap.
- **Opening Chat** never attaches to the terminal, so it doesn't resize anything on your desktop.

## Notifications

iOS closes the app's SSH connection in the background, so the phone can't see an agent start waiting. Your machine sends the notification instead:
- **The notifier:** `herdr-notify` is a short Python script running as a systemd user service. It follows `hc events` and, when an agent becomes blocked, finishes a turn or publishes a [review card](#review-cards), pushes to Apple over HTTP/2 with your APNs key.
- **Your phone's address:** the app hands its push token to the machine over the open connection, in `~/.config/herdr-ios/devices/`.

Setup needs a paid Apple Developer account:
1. Create an APNs key at developer.apple.com → Certificates, IDs & Profiles → Keys, with Apple Push Notifications service enabled.
2. Install the notifier, either from the app (Settings → Notifications → Set up on <machine>, then choose the `.p8`) or from your Mac:
   ```sh
   scripts/install-notifier.sh <ssh host> AuthKey_XXXXXXXXXX.p8 <team id> <bundle id>
   ```
3. Open Herdr while connected and allow notifications. Settings → Notifications → Send a test.

With several machines, a tapped notification switches to the one it came from. That needs notifier 2.0.0 or newer, and the app must have connected to that machine once; older notifiers don't say where they run, so their taps open on the machine you're connected to. Settings → Notifications shows the installed version and offers an update when the app has a newer one.

Removing a machine while connected to it also takes your phone off its list. Otherwise its notifications continue until you delete the phone's file in `~/.config/herdr-ios/devices/` there.

The key stays on your machine in `~/.config/herdr-ios`, readable only by you. Sub-agents and plain shells don't notify, and you can tune what does in `~/.config/herdr-ios/notify.json`:

```json
{"on": ["blocked", "done"], "subagents": false, "reviews": true, "detail": true}
```

A "needs you" push shows the question, a few lines of what is being approved, and the options, so anyone near your phone can read them. Set `"detail": false` to leave out what the agent's screen and title say, and a review's title and summary. Restart the service after a change: `systemctl --user restart herdr-notify`.

A review card gives one push, with its title and the first line of its summary, and a tap opens it. It stands in for that agent's "finished" push, so one piece of work doesn't ring twice; "needs you" always comes through. Set `"reviews": false` for no pushes about cards. This needs notifier 2.1.0 or newer on the machine the card is on.

Changes made while the notifier or `hc events` restarts are pushed when it's back. Failed pushes are tried again for about five minutes, as long as the agent still needs you.

## Review cards

An agent can publish a card about finished work: a title, a few lines, before/after pictures, facts, and the one decision it needs. The app lists new ones on Home under **To review**. **Approve** or **Comment** answers it: the app saves the answer beside the card, then sends the agent one line that names the card and says `approve` or `comment`. The agent reads the answer with `herdr-review wait <id>`, which returns at once for an answered card. An approval is only a message: the app merges and runs nothing.

**For people:** copy [`Tools/herdr-review/herdr-review`](Tools/herdr-review/herdr-review) to a folder on the PATH of the machine your agents run on. It's one Python file (3.9+) with nothing to install. Then add something like this to your agents' instructions:

> When you finish work worth looking at, publish a review card. Run `herdr-review --help` first. If you get a line that starts with `Review: answered`, run the `herdr-review wait` command in it to read the answer.

**For agents:** make a folder with a `card.json` and its images, then:

```sh
id=$(herdr-review publish ./card)        # checks it, publishes it, prints its id
herdr-review wait "$id" --timeout 100    # prints {"verdict": "approve" | "comment", "text": …}
```

`herdr-review --help` has the whole format and an example. `list`, `show <id>` and `rm <id>` do the rest.

- **If the agent can't be told:** the answer is still saved, and `herdr-review wait` returns it. The app says so, and only you can send the message again. It tells the agent only if the program in the card's terminal was already running when the card was published.
- **Where cards are:** in `~/.local/share/herdr/reviews/<id>`, readable only by you. The core's `herdr-reviews` document lists the newest 100, so apps hear about a new card at once.
- **What is refused:** anything but plain image files from the card's own folder, links that aren't https, and cards over the size limits. Invisible and text-reordering characters are written out, such as `\u{202E}`.
- **How long they stay:** until answered, then 30 days. A card that isn't on the list any more goes 30 days after it was published.
- **An approval is only a message.** Nothing is merged or deployed by it.

## Build and run

Requirements:
- **Mac:** macOS with Xcode 26.2+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- **Phone:** iOS 26.
- **Optional:** [bun](https://bun.sh), to bundle your mods.
- **Your machine:** herdr-core 0.1.11+, reachable over SSH; python3 for Chat.

```sh
git clone https://github.com/zzulanas/herdr-ios && cd herdr-ios
cp Config/Local.example.xcconfig Config/Local.xcconfig   # your team id and bundle id
xcodegen generate
open Herdr.xcodeproj                                     # run the Herdr scheme
```

Command-line builds need `-skipPackagePluginValidation` (SwiftTerm ships a build plugin).

Release builds leave out your Mac's folder names; keep the `.dSYM` next to the app to read crash reports. To check a built app, mods included: `scripts/hide-build-paths.sh --check path/to/Herdr.app`.

### Your mods

List the mods to bundle in `Config/mods.txt`, one per line. Each line has the folder name in `~/.config/herdr-app/mods`, plus the block id it uses in the desktop layout if that differs from the name:

```
linear
prs
my-drawer drawer
```

The pre-build step bundles them with bun into `App/Resources/Mods`. That folder is gitignored, so each person ships their own mods. Machine-specific tweaks to a mod's `exec` go in `Config/host-local.js`, also gitignored:

```js
herdrIOS.onExec((cmd, args, on) => ({ cmd, args }))
```

## Layout

```
Packages/HerdrKit     protocol and model (SwiftPM, platform-independent, unit-tested)
  HerdrClient         framing, JSON-RPC, terminal streams with credit, events
  Layout / Names      the herdr-app layout doc: parse and edit, keeping unknown fields
  ReviewCard          review cards, their index and answers: reading and checking
  ReviewReply         answers: saving one, telling the right agent once
  ReviewLoader        loads cards and pictures in pieces, checks they are whole, and caches them
  herdr-probe         macOS CLI that speaks the protocol over `ssh <host>`
App/Sources
  Net                 Citadel SSH transport, Keychain key store, host-key pinning
  Store               AppStore: connection, live terminals and layout, attention, actions
  UI                  SwiftUI screens, theme, terminal (SwiftTerm)
  Chat                transcript reader and Chat view
  Reviews             review cards: Home's list, the card, pictures, answering
  Mods                JavaScriptCore mod host and SwiftUI renderer
NotifyTests/          tests for the notifier script
Tools/herdr-review    publishes review cards from the machine agents run on (Python)
scripts/              mod bundling and a headless mod test
```

Tests:
- **Protocol and model:** `cd Packages/HerdrKit && swift test`.
- **Notifier:** `python3 -m unittest discover -s NotifyTests`. It runs the script against a fake `hc` and a fake `curl`, so nothing is sent.
- **Review card publisher:** `python3 -m unittest discover Tools/herdr-review`. It shares its fixtures with the Swift tests: a card one refuses, the other must refuse for the same reason.
- **UI:** run the `HerdrUITests` target against a real box in watch-only mode. Set `HERDR_DEBUG_KEY_PATH` and `HERDR_TEST_TERMINAL`.
- **Demo data:** `HERDR_DEMO=1` launches with fake data, which is how these screenshots were made. `HERDR_DEMO_MACHINES=1` adds a second machine. `HERDR_DEMO_REVIEWS=1` adds review cards; `App/Sources/Reviews/DemoReviews.swift` lists the other values, and those of `HERDR_DEMO_ANSWER`.

## Status

This is early. It's tested against herdr-core 0.1.14 on a real Linux machine. Known gaps:
- Chat covers Claude Code only.
- Replying straight from a notification (Yes/No) isn't built yet; tapping opens the agent or the review.
- Of machines added inside herdr-core (`hc machine add`), only the agents and terminals are listed, not their spaces.

## Credits

- [herdr](https://herdr.dev) and [herdr-app](https://github.com/herdrdev/herdr-app) by [ogulcancelik](https://github.com/ogulcancelik); this app's icon, themes and program icons come from herdr-app.
- The Chat view was inspired by [Heeler](https://github.com/ZingerLittleBee/Heeler).
- See [NOTICE](NOTICE) for third-party licenses.

Not affiliated with or endorsed by the herdr project.

## License

[Apache-2.0](LICENSE)
