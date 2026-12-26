# Twenty-Nine

The Indian trick-taking card game **29** for Android: four players, two teams, a secret trump. Play alone against three AI players, or with friends.

**[Download the Android app](https://github.com/gauravchaube21/twenty-nine/releases/latest)** (the `.apk` file under "Assets"; 64-bit phones)

![Card table in The Lemon Garden](docs/pictures/table.jpg)

## What it offers
- One to four people; AI players with four levels (Easy, Medium, Hard, Expert) fill the empty seats. The AI never sees hidden cards.
- Play with friends nearby, on the same Wi-Fi or one phone's hotspot, without internet. Or over the internet, from anywhere.
- Six themes with their own cards, music and animations. Switch at any time, also in the middle of a hand.
- A short interactive lesson for beginners, house rules (also single hand for 3 or 6 points), statistics, and a saved game you can continue in the middle of a hand.

![The home screen](docs/pictures/home.jpg)

![Bidding: who is in front, partner or opponent](docs/pictures/bidding.jpg)

![Five of the themes](docs/pictures/themes.jpg)

## Install
1. Open the download page on your phone and tap the `.apk` file.
2. Android asks whether your browser may install apps: allow it for this one.
3. For an update, install the new file over the old version. Your saved game stays.

## Play with friends
**Nearby:** one person taps **Play with friends > Open a table > Nearby**. The others tap **Join a table > Nearby** and pick it from the list, or type its code.

**Over the internet:** the person who opens the table sends you a code of 16 letters and numbers. Tap **Play with friends > Join a table > Over the internet** and paste the whole message or type the code.
Joining needs nothing else. Opening a table over the internet needs a private table key from the person who runs the relay.

Then tap a seat. Players opposite each other are partners. With two or more people the owner can start.

Everybody needs the same version of the app.

![The lobby](docs/pictures/lobby.jpg)

## Rules
See [docs/RULES.md](docs/RULES.md). In short: cards rank J, 9, A, 10, K, Q, 8, 7; jacks are worth 3 points, nines 2, aces and tens 1. The highest bidder picks a secret trump, and their team
must take at least as many points as they bid.

## Permissions and privacy
The app has no ads, no accounts and no tracking. It asks for network permissions only for playing with friends. Over the internet, messages are encrypted on the phones; the relay (a small Cloudflare Worker, see [relay](relay)) sees IP addresses, times and message sizes, but no names, cards or moves.

## Building
Godot 4.8. `tools/build.sh android` needs your own signing key. `godot --headless --path . -s tools/sim.gd -- --matches 10` plays AI matches as a check.

## Credits
Made with [Godot](https://godotengine.org) (MIT licence). Fonts under the SIL Open Font License. Licence texts are in [licenses](licenses). Pictures and music were generated for this game.
