# HCG Portal 0.1.0~beta6: physical test (no SSH needed)

Beta 6 repairs the layout that hid 0.1.0~beta5 on the iPhone 11 Pro Max (*"no room between the clock and the
obstacles"*). It is a separate candidate: **not published and not device-validated** until you confirm the
criteria below. Beta 5 stays available for diagnostics and rollback.

## Devices

1. **Primary:** iPhone 11 Pro Max (iPhone12,5), iOS 17.4 (21E217), Dopamine, ElleKit 1.2. Run every step.
2. **Compatibility:** iPhone 13 Pro, iOS 16.5. Run steps 1–9, 12 and 15.

## Install

1. Settings › HCG Portal › **Enable HCG Portal** → off.
2. Save the `.deb` to Files. In Filza, check its SHA-256 against the value given with the package.
3. Tap the `.deb` › Share › **Open in Sileo** (or install it in Filza). Respring.

## Test, in this order

After each step marked **D**, open Settings › HCG Portal › **Rendering Diagnostics**, tap **Refresh**, then **Copy
Diagnostics**. The new section **LAST PRESENTATION ATTEMPT** shows the geometry of the last time Portal tried to
appear. It stays there after the Cover Sheet closes.

| # | Do | Pass when |
|---|---|---|
| 1 | Install as above | no error; no Safe Mode after the respring |
| 2 | Settings › HCG Portal | the page opens. **D**: stage 3 *SpringBoard answered*, stage 4 `0.1.0-beta6` |
| 3 | **Visual Test in Settings**: tap the portal, a destination, outside | menu opens, *responds* message, menu closes |
| 4 | Turn on **Enable HCG Portal** and **Cover Sheet Test Orb**. Lock, wake, look at the Lock Screen | nothing of Portal while locked |
| 5 | Unlock (swipe up), then pull the Cover Sheet down from the top | the pink **PORTAL TEST** orb (88 pt, centred) appears |
| 6 | Tap the test orb 3 times | `taps: 3`. **D**: mode *Cover Sheet TEST ORB*, *on screen: YES*, *reaches: PORTAL* |
| 7 | Turn **Cover Sheet Test Orb** off. Pull the Cover Sheet down again | **the full portal appears**, clear of the clock, notifications, flashlight and camera. **D**: stage *11b Placement* ✓ |
| 8 | Tap the portal, then tap outside | the menu opens and closes |
| 9 | Tap the portal › Nexus (HCG Nexus 0.6.0~beta1, *Let HCG Apps Open Nexus* on) | the Cover Sheet closes and Nexus opens |
| 10 | With many notifications, pull the Cover Sheet down | the portal moves, shrinks or becomes the small orb; if it hides, **D**: *solver: NO SAFE POSITION* says why |
| 11 | Settings › HCG Portal › **Compact Orb** on, pull down | the small 56 pt orb; tap opens the menu. Turn it off |
| 12 | Pull down, open the menu, press the side button | gone at once; nothing on the Lock Screen when you wake it |
| 13 | 10× lock, unlock, pull down, tap the portal, tap outside | always works; never shown while locked |
| 14 | During all of the above | SpringBoard stays responsive; no respring by itself |
| 15 | Kill switch: create an empty `/var/mobile/Library/Preferences/com.hakmicapitalgroup.portal.disabled` (Filza), respring | *Kill switch on*; nothing appears. Delete it and respring to undo |

**Stop at once** if Portal appears on the locked Lock Screen or anything opens after you locked the iPhone. Turn
Enable off, copy the diagnostics and send them.

## If the portal does not appear at step 7

Send **Copy Diagnostics**. In **LAST PRESENTATION ATTEMPT** (or **LAST FAILED ATTEMPT**):

- **obstacles** lists every rectangle Portal kept, and **ignored** every view it skipped, with the reason. Page-sized
  containers are reported as *page-sized container: its visible children are measured*.
- **candidates** lists every position tried, with the tallest free gap and the obstacle that ended it.
- **clock** says whether the clock was measured or estimated.
- **overlay** / **orb** / **on screen** / **touch at the orb's centre** say what was actually drawn and touchable.

## Recovery

- **Turn it off:** Settings › HCG Portal › Enable off.
- **Back to beta 5:** in NewTerm, `sudo apt install --allow-downgrades com.hakmicapitalgroup.portal=0.1.0~beta5`,
  then respring (or install the beta 5 `.deb` from HCG Repo Candidate).
- **Remove:** uninstall **HCG Portal (Beta)** in Sileo or Zebra, then respring.
- **Safe Mode:** remove it in Sileo or Zebra before you exit Safe Mode.
- **SpringBoard keeps crashing:** reboot (Dopamine starts without tweaks), turn *Tweak Injection* off in the Dopamine
  app, jailbreak, uninstall Portal, then turn injection back on.
