# WiZ local UDP API

How a WiZ bulb is controlled over the local network, as the setPilot app uses it. Written against
an RGB bulb (module ESP25_SHRGB_01) on firmware 1.38.0; other models and firmware may differ. It
covers the local API only: the WiZ app's account, cloud and setup aren't involved.

> **Only partly tested, on one bulb.** Much of what's here has been tried on that one bulb, but
> not all of it, and nothing on any other model or firmware. Treat it as a guide, not a
> specification. Sections that haven't been tried at all say so.

## Messages

Requests are JSON sent by UDP to the bulb's **port 38899**, one message per datagram:

```json
{"method": "getPilot", "params": {}}
```

The bulb answers the sender with the same `method` and either a `result` or an `error`:

```json
{"method": "getPilot", "env": "pro", "result": {"mac": "a8bb50000000", "rssi": -60, "state": true, "sceneId": 0, "temp": 2700, "dimming": 60}}
```

```json
{"method": "getTelemetry", "env": "pro", "error": {"code": -32602, "message": "Invalid parameter"}}
```

`-32601` ("Method not found") means the bulb doesn't take that method, at least not over UDP.

UDP can drop messages, so one-off requests are worth resending until a reply with the same
method arrives. pywizlight sends up to six times, 0.75 s apart at first, doubling to at most
3 s (about 11 s in all). The app is quicker to give up: up to five sends, 0.4 s apart at first,
doubling to at most 1.5 s, so the last goes at about 4 s. Rapid changes (dragging a slider) aren't resent; the next one supersedes them.

## Finding bulbs

Send `registration` with `"register": false` to the broadcast address of the local network:

```json
{"method": "registration", "params": {"phoneMac": "AAAAAAAAAAAA", "register": false, "phoneIp": "1.2.3.4", "id": "1"}}
```

Each bulb answers with its MAC (`result.mac`). The MAC and IP in the request are placeholders: with
`register` false the bulb doesn't use them.

## Reading the light: getPilot

`getPilot` returns the current state:

| Key | Meaning |
|---|---|
| `state` | on (`true`) or off |
| `dimming` | brightness, 10–100 % |
| `r` `g` `b` `c` `w` | red, green, blue, cool white, warm white, 0–255 (when set as colour) |
| `temp` | colour temperature in kelvin (when set as one) |
| `sceneId` | the scene playing, or 0 |
| `speed` | the scene's speed |
| `schdPsetId` | present while a Rhythm (schedule) is running |
| `mac`, `rssi` | the bulb's MAC and Wi-Fi signal strength |

It reports what was last set, so it can't show how the bulb remaps a colour internally.

## Setting the light: setPilot

`setPilot` takes any of:

| Key | Meaning |
|---|---|
| `r` `g` `b` `c` `w` | channels, 0–255. Not LED drive: with a white channel lit, the colours act more like proportions |
| `temp` | kelvin; clamped to the bulb's range (2200–6500 K here; `getModelConfig`'s `cctRange`) |
| `sceneId` | a built-in scene (1–40 on this bulb), or a custom one (see Scenes) |
| `speed` | scene speed, 10–200 |
| `dimming` | 10–100 (the bulb's minimum is `getModelConfig`'s `minDimLevel`) |
| `dimDelta` | a relative change in brightness, added to the current level |
| `state` | `false` keeps or switches the bulb off; `true` switches it on |
| `trans` | fade time for this change, in ms |
| `ratio` | the split between the two heads of a dual-head fitting (per pywizlight; untested here) |
| `devices` | on a light of several separately addressable parts, which parts the change goes to, as a mask (1 the first, 2 the second, 3 both); left out, all of them. 0, more than 255, or a mask with no part the light has is rejected (untested here; see Multi-zone lights) |

A colour, a temperature and a scene are alternatives: send one of them.

Things worth knowing:

- **A `setPilot` without `state` switches the bulb on.** To change the light while it's off, include
  `"state": false`; the change shows when it's next switched on.
- **`speed` is ignored when sent with anything else**, so send it in a `setPilot` of its own, after
  the scene.
- Some valid parameters are ignored in combination with others, so it's safest to send only what
  changed, and to read the state back afterwards. The bulb replies `{"success": true}` even when it
  hasn't applied everything.
- Setting all five channels to 0 returns an error rather than turning the bulb off.
- Every change fades. Without `trans`, the bulb uses its own fade times (`getUserConfig`'s `fadeIn`
  and `fadeOut`). Switching off always uses `fadeOut`, whatever `trans` says.

`setState` (`{"state": true}` or `false`) only switches the bulb on or off.

## Scenes

`sceneId` 1–40 are the built-in scenes (Ocean, Romance, Sunset, … Dim-to-warm). The bulb also
plays a scene sent with the request, which is how the app's custom scenes work:

```json
{"method": "setPilot", "params": {"sceneId": 300, "elm": {"modifier": 1, "support": 17, "steps": [
  [0, 255, 60, 0, 0, 0, 0, 100, 2000, 2000, 0, 0, 0],
  [1, 0, 0, 0, 0, 0, 2700, 100, 2000, 2000, 0, 0, 0]
]}}}
```

- `sceneId` must be 266 or more: 256–265 are the bulb's stored custom scenes, which would play instead.
- 1 to 12 `steps`, each exactly 13 numbers (see below).

The other keys of `elm`:

| Key | Meaning |
|---|---|
| `modifier` | Required, below 108 (or the scene is rejected; send 0–107: a negative number isn't rejected, but doesn't mean anything useful). On this bulb only two values change anything: **4** replaces every step's hold and fade with 1500 ms each, and **5** with 400 and 500 ms. Every other value, 1 included, keeps each step's own timing; 100 and above play as 1. A multi-zone light uses more of them: see Multi-zone lights |
| `support` | A bit mask of the kinds of light the scene is for. It must include the bit for the kind of light: 1 for any colour light, a multi-zone colour string included, whatever its `lightType` (so odd numbers do; 17 works). Without it the light doesn't play the scene, and doesn't say so |
| `initStep` | The step to start on, from 0 (the default) to one less than the number of steps |
| `gradient`, `gradientStatic`, `direction`, `rand` | Accepted (`direction` must be 0 or 1; `gradient` defaults to true, `gradientStatic` to false, the others to 0) but have no effect on this bulb. For what the first three do on a multi-zone light, see Multi-zone lights; nothing is known to use `rand` |

Each step:

| # | Meaning |
|---|---|
| 0 | mode: 0 colour, 1 temperature (as setPilot sends it; other values may be taken either way, by firmware) |
| 1–5 | red, green, blue, **warm**, **cool** (0–255; colour steps) |
| 6 | kelvin (temperature steps) |
| 7 | level, 0–100 % (see below) |
| 8 | hold, ms |
| 9 | fade into the next step, ms |
| 10 | timing jitter (see below); 0 for none |
| 11 | not read by the bulb; send 0 |
| 12 | with modifier 0 or 100 on a multi-zone light, how many zones the step covers (0 counts as 1); no effect otherwise; send 0 |

**Level isn't a brightness control for most colours.** It scales the step's channels, but the bulb
then scales many colours back up to full strength: mixes such as red with warm white, magenta, or
equal red, green and blue look the same at most levels and only dim once the level is very low.
Temperatures below 2700 K are mixed from red and warm white, so they behave the same way. A single
channel (red alone, say, or only warm or cool white, as at 2700 K and above) dims with the level
as you'd expect. To dim a whole scene, use `dimming`, which can be sent while it plays.

**Jitter** varies a step's hold and fade at random each time it plays. It's a bit field:

| Bits | Value | Choices |
|---|---|---|
| 0–1 | how often | 0: every time, 1: 10 %, 2: 50 %, 3: 90 % of the time |
| 2–4 | hold, up to ± | 0: none, 1: 10 %, 2: 25 %, 3: 75 %, 4 or 7: 100 %, 5–6: none |
| 5–7 | fade, up to ± | 0: none, 1: 10 %, 2: 25 %, 3: 50 %, 4: 75 %, 5: 100 %, 6–7: none |

So `176` (fade 5, hold 4, every time) is the most jitter. The amount is random up to the limit, in
either direction, and never takes a time below 20 ms.

A colour step with all five channels at 0 plays as dark (the bulb stays on), which makes a blink
in a scene.

Nothing is stored on the bulb; it can't report the steps back, so an app has to keep its own copy.

## Multi-zone lights

> **Untested:** this is how firmware 1.39 behaves on lights whose LEDs are split into zones (a
> fairy-light string with 8 colour zones, say). None of it has been tried on such a light, and
> firmware 1.38 differs (there, for one, modifier 0 plays the whole light as one).

`getModelConfig` says how the light is laid out:

| Key | Meaning |
|---|---|
| `devTotal` | its separately addressable parts (1–8): what `devices` picks from |
| `headTotal` | how many lights (LEDs) it has |
| `swHead` | how many zones they're split into: `headTotal` ÷ `swHead` lights make a zone |
| `numHeads` | how many lights a part has, so its zones are `numHeads` ÷ (`headTotal` ÷ `swHead`) |
| `hasGradient` | whether it can blend neighbouring colours |
| `lightType` | its light type (1 for a colour light; a multi-zone colour string may report another, 6 say) |

A light with zones is set up in one of two ways:

- **Several parts** (`devTotal` above 1): each part is usually one zone (a dual-head fitting
  reports two parts too, one per head). `setPilot`'s `devices` sends a change to some of them, so
  zones are coloured one `setPilot` per colour (one with `"devices": 5` colours the first and
  third alike). A custom scene plays on each part on its own: a part of one zone shows the steps
  as a whole, a colour at a time, whatever the modifier, and a part with several zones plays
  them as a light of one part with zones does.
- **One part with zones** (`devTotal` 1, two or more zones): a colour, temperature or built-in
  scene colours every zone alike, and `devices` takes only 1. Zones can be coloured apart only by
  a custom scene laid along the light (modifier 0 or 100, below): one `setPilot` does it.

`devices` elsewhere:

- `getPilot` takes a part's **number** (0 the first), not a mask, and reads that part; its reply
  gives it back as a mask (`"devices": 2` reads the third part, and answers `"devices": 4`).
  Without it, the first part. It never reports the zones' colours, only the scene playing.
- `pulse` and `setEffect` take a mask; `getModelConfig`, `getUserConfig` and other configuration
  reads take a mask and read its lowest part.
- `setState` takes none: it switches every part.
- A light of several parts sends up to one `syncPilot` push for each part, each with its
  `devices` mask.
- Sent to several parts, a `setPilot` is answered with the last part's answer, so a refusal from
  another may not be reported.

How a custom scene plays on a multi-zone light, by `modifier`:

| `modifier` | What it does |
|---|---|
| 0, 100 | a fixed layout: the steps laid along the light in order, a zone each (or as many as the step's number 12 says), repeated to fill it. It doesn't move |
| 101 | scroll: the colours move along a zone at a time |
| 102 | twinkle: alternate zones take a random step's colour while the others dim |
| 103 | random colours: every zone a random step's colour each time |
| 104 | fast comets: fading comets run along it |
| 105 | the whole string together, step to step, as a bulb plays a scene |
| 106 | grow from the centre, hold, fade out from the centre, and again |
| 107 | as 106, with a brightness pulse after the hold |

This is on a light of one part with zones, or a part with several; a part of one zone plays them
as a whole, as above. 1–99 play as on a bulb (4 and 5 with their fixed timings). The other fields:

- `gradient` blends neighbouring colours with 101, 103, 106 and 107; `gradientStatic` softens the
  joins between zones in the fixed layout of 0 and 100. Both only on a light whose `hasGradient` is
  1; otherwise the zones stay hard-edged.
- `direction` 1 reverses the fixed layout, or the end 101 and 104 start from.
- `rand` is accepted, but nothing is known to use it.
- A step's number 12 counts its zones, and only with 0 or 100.

**Always send `speed` (10–200) with a custom scene for one of these.** At speed 0 every custom
scene starts at a random step and ignores its modifier: a light of one part with zones plays it as
the fixed layout, and each part of one zone shows one step at a time. A speed sent later
may not start it again. (`speed` is 0 or 10–200 on this firmware.)

**Some modifiers are expected to flash quickly.** On a light of 8 zones at speed 100, 104 is
expected to change the light about 19 times a second, 107 about 7, 101 about 4.5 and 106 about 3.
A higher speed makes them faster and a lower one slower: 104 is about 3 times a second or more
above speed 15, 107 above 44, 106 above 89, and 101 above 43, rising to about 50 times a second at
200. A light with more zones may be faster. 102 twinkles whatever the steps say: about twice a
second at speed 100, about 3 times a second or more above speed 134 and about 4.4 at 200, and its
random variation can briefly make it faster; 103 and 105 follow the steps' own hold and fade. For a
calm result, use 0 or 100, or 105 with long steps.

## Live updates

To hear about changes made elsewhere (the WiZ app, a remote, a schedule), register with the bulb:

```json
{"method": "registration", "params": {"phoneMac": "a1b2c3d4e5f6", "register": true, "phoneIp": "192.168.1.20"}}
```

The bulb then sends `syncPilot` messages to **port 38900** at `phoneIp` whenever its state changes,
with the same keys as `getPilot`. Registration lapses, so repeat it (the app re-registers every
20 s). A firewall can block the pushes even when registration succeeds.

## The bulb's settings: setUserConfig

> **Untested:** `setUserConfig` hasn't been tried on a bulb yet.

`getUserConfig` reads the bulb's own settings and `setUserConfig` changes them. setPilot only
offers it in the console: a mistake here changes how the bulb behaves for every app, and some of
it only shows at the next power-on.

```json
{"method": "setUserConfig", "params": {"userConfigTs": 0, "fadeIn": 450, "fadeOut": 500}}
```

`userConfigTs` is required. It versions the settings: a
non-zero value equal to the stored one changes nothing, any other value applies the request and
stores it, and 0 always applies without storing. Every other key is optional, and only the keys
sent change:

| Key | Meaning | Takes effect |
|---|---|---|
| `fadeIn`, `fadeOut` | the fade times used without `trans`, ms | at once |
| `dftDim` | brightness at power-on, % | next power-on |
| `startupMode` | power-on behaviour: `"default"`, `"wizclick"` or `"lastStatus"` | next power-on |
| `po` | after a power cut, go back to the state before it | next power-on |
| `poRhy` | after a power cut, carry on with the Rhythm too | next power-on |
| `minDimming` | a minimum brightness, %, on bulbs that support one | at once |
| `dim2WarmPoints` | the curve the Dim-to-warm scene follows: exactly five `[kelvin, dimming]` pairs (kelvin is still held to the bulb's range) | at once |
| `autoUpd` | automatic firmware updates | at once |

Unknown keys are ignored. A missing `userConfigTs` or a bad value (four `dim2WarmPoints` pairs,
say) is refused as an invalid parameter.

## Signed requests

Some newer firmware answers with `"env": "pro"` and an `hmac` key, and wants writes signed:
unsigned, `setPilot` fails with "Invalid parameter"; with a bad signature, with code `-32605`
("Security error"). Reads still work unsigned.

> **Untested:** this is how pywizlight signs requests; it hasn't been tried here on a bulb that
> needs signing.

The key is the home's `udp_signing_key` (32 hex digits), from the WiZ app's export of the home
for local integration. To sign a request, add `sigTs` (the current Unix time in seconds) to
`params`, then add `"env": "pro"` and `hmac`: the Base64 HMAC-SHA256 of the compact `params`
JSON (no spaces), keyed with the hex-decoded key.

```json
{"method": "setPilot", "env": "pro", "params": {"state": true, "sigTs": 1790441723}, "hmac": "vARMv4JpVsxYabcBovABd25ISBzYT8+71v0CUtpU1sg="}
```

(Key `00112233445566778899aabbccddeeff`.) The bulb refuses a `sigTs` more than about a minute
old, so the clock has to be right. setPilot signs everything it sends to a bulb that has a key set,
except the console's raw messages, which go as typed.

## What the bulb takes over UDP

Firmware 1.38.0 accepts these 36 methods over the local network:

- **Reads:** getPilot, getDevInfo, getSystemConfig, getModelConfig, getUserConfig, getCctTable,
  getColorProfile, getPowerProfile, getPower, getTime, getEffect, getTelemetry, getIotpOTAStatus,
  getFavs, getScenario, getSensor, getSensorConfig, getLuxSensing, getAcc, getWifiBeaconing,
  getWifiProcessing, getWifiProcessingData. Reads for features a bulb doesn't have may answer with
  an error ("Invalid parameter" for some on this bulb).
- **Actions:** registration, pulse (a brief brightness blink), syncBroadcastPilot, syncAmbience,
  syncAccEvt, syncScnrEvt, camSelfTest, setTest.
- **Writes:** setPilot, setState, setEffect, setExtendedLightMode (stores a scene in one of the
  bulb's slots, which may hold the WiZ app's scenes), setSystemConfig (home, environment and
  region), setUserConfig (the bulb's own settings; see above).

Its other methods, including reboot, factory reset and the other configuration setters (model
configuration, Wi-Fi), aren't available over UDP.

The app's console lists these methods with starting params, and sends any other name as typed.
