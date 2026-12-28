# WristTurn: turn alerts on a Mi Band 8, from an iPhone

The iPhone works out the route and sends each turn as a notification. Mi Fitness passes it to the band. Nothing is installed on the band.

**Status: not yet compiled or run on a real device.** Treat the first build as a test.

## What it does and doesn't do

| You asked for | What you get |
|---|---|
| Google Maps and Waze | Paste a share link to set the destination, and open the same place in either app. |
| Map on the band | No. Text only: arrow, distance, road name. |
| YouTube on the band | No. The band can't play video or mirror a phone. |
| Spotify and Apple Music on the band | No apps on the band. The band's Music screen controls what plays on the iPhone. |

WristTurn uses its own route (OpenStreetMap data), with no live traffic. It can differ from the route Google Maps or Waze picks. There is no motorcycle mode.

## Install with a Mac

Needs Xcode 16 or later and an iPhone on iOS 17 or later.

1. Open `WristTurn.xcodeproj`.
2. Click the WristTurn target, then **Signing & Capabilities**. Choose your Apple ID under Team.
3. Change the bundle identifier from `com.example.wristturn` to something of your own, such as `com.yourname.wristturn`.
4. Plug in the iPhone, choose it at the top, and press Run.
5. If asked, turn on **Developer Mode** (Settings > Privacy & Security) and trust your profile (Settings > General > VPN & Device Management).

With a free Apple ID the app stops opening after 7 days. Press Run again to renew it.

## Install without a Mac (untested)

1. Create a GitHub repository and upload everything in this folder. Check that `.github/workflows/build.yml` is there, because hidden folders are easy to miss.
2. Open **Actions**, run **Build unsigned IPA**, and download the artifact.
3. Unzip it, then install the `.ipa` with Sideloadly or AltStore from a computer, signing with your Apple ID. A free Apple ID needs re-signing every 7 days.

## Set up the band

1. Pair the band in **Mi Fitness** as usual.
2. iPhone **Settings > Bluetooth** > (i) next to the band > turn on **Share System Notifications**, if shown.
3. Open WristTurn, allow Location (Precise) and Notifications.
4. In WristTurn tap **Send test alert**, then lock the iPhone.
5. In Mi Fitness, open the band's notification settings and turn on WristTurn. Menu names vary by version.
6. Send the test alert again. If the arrow shows as a blank box, turn **Arrow symbols** off.

## Use it

1. In Google Maps or Waze, choose a place, tap Share, then copy the link.
2. In WristTurn tap **Paste a Google Maps or Waze link** and check the pin. You can also just search.
3. Choose Car, Bicycle or Walk and tap **Start navigation**.
4. Lock the phone. Don't swipe the app away, or guidance stops.

To hear Google Maps or Waze voice too, tap **Open in Google Maps** or **Open in Waze** after starting. Where the two disagree, the band follows WristTurn's route.

Set the destination before you set off.

## First tests

- [ ] Test alert reaches the locked phone and the band
- [ ] Demo ride sends several turns, then ARRIVED
- [ ] A Google Maps link lands the pin in the right place
- [ ] A Waze link lands the pin in the right place
- [ ] A short walk: alerts arrive before the turns
- [ ] Take a wrong turn: a "New route" alert follows

## If something fails

- **Build error:** copy the first red error message and send it back for a fix.
- **Phone shows alerts, band doesn't:** check Mi Fitness notification settings, Bluetooth, and that no Focus mode is silencing WristTurn.
- **Link not recognised:** search for the place by name.
