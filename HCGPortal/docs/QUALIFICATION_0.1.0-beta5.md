# HCG Portal 0.1.0~beta5: physical test (no SSH needed)

Beta 5 is a **diagnostic candidate** in HCG Repo Candidate (temporarily free). It is not device-validated until you confirm the 14
criteria below. Everything is done on the iPhone.

## Test devices

1. **Primary:** iPhone 11 Pro Max, iOS 17.4, Dopamine (rootless). Run all 14 criteria here first.
2. **Compatibility:** iPhone 13 Pro, iOS 16.5. Run criteria 1–8, 11 and 14, and send Copy Diagnostics from each phone.

## Install from HCG Repo Candidate (recommended)

1. **If Portal is installed and on, turn it off first:** Settings › HCG Portal › Enable HCG Portal → off.
2. Sileo or Zebra: add the source `https://repo.hakmicapitalgroup.com/repo/candidate/` if it isn't already there,
   then refresh.
3. Open **HCG Portal (Beta)**, check the version reads **0.1.0~beta5**, then tap Upgrade (or Get) and confirm.
4. **Respring** when asked.
5. Check it is the approved package: in NewTerm, `dpkg-query -W com.hakmicapitalgroup.portal` prints `0.1.0~beta5`.
   The package manager has already verified the download against the repository's SHA-256
   `4e00a61a3333917f2cdb3bf1da2d2104007101d7104b6476b2d461800200e09f`. Rendering Diagnostics stage 4 also shows
   `0.1.0-beta5`.

## Or install the file (Files app, Sileo or Filza)

1. Save `com.hakmicapitalgroup.portal_0.1.0~beta5_iphoneos-arm64.deb` to the Files app (AirDrop, iCloud Drive or a
   download).
2. Before installing, check the SHA-256 shown in Filza (long-press the file › Get Info › SHA-256 where available)
   against `4e00a61a3333917f2cdb3bf1da2d2104007101d7104b6476b2d461800200e09f` (385,444 bytes).
3. Turn Portal off first if it is installed and on (as above).
4. In Files, tap the `.deb` › Share › **Open in Sileo** (or open it in Filza and tap Install). Confirm, then
   **Respring**.

## Test, in this order

Open Settings › HCG Portal › **Rendering Diagnostics** after each numbered step marked **D**, and tap **Copy
Diagnostics** whenever something does not match. Send the copied text: it records each stage with times.

| # | Criterion | Do | Pass when |
|---|---|---|---|
| 1 | Installation | Install as above | Sileo or Filza finishes without error |
| 2 | Respring | Respring | no Safe Mode |
| 3 | Settings opens | Settings › HCG Portal | the page opens. **D**: stage 3 says *SpringBoard answered*, stage 4 shows `0.1.0-beta5` |
| 4 | Preview orb appears | HCG Portal › **Visual Test in Settings** | the portal is drawn and turning; checks *Renderer*, *Artwork*, *Layout*, *Animation* show ✓ |
| 5 | Preview responds | In the Visual Test, tap the portal, tap a destination, tap outside | menu opens; *"Test: … responds"* appears; the menu closes; checks *Orb tapped*, *Menu opened* and *Destination tapped* show ✓ |
| 6 | Protected while locked | Turn on **Enable HCG Portal** and **Cover Sheet Test Orb**. Lock. Wake. Look at Face ID recognising you without swiping | nothing of Portal on the Lock Screen. **D** (after unlocking): history shows *access locked* while locked |
| 7 | Unlocked Cover Sheet displays Portal | Unlock and swipe up, then pull the Cover Sheet down from the top | the pink **PORTAL TEST** orb appears. **D**: stages 9–13 ✓ |
| 8 | Orb responds | Tap the test orb 3 times | its count shows `taps: 3`. **D**: *testOrb: 3 taps* |
| 9 | Menu opens and closes | Turn **Cover Sheet Test Orb off**. Pull down again, tap the portal, then tap outside | the full portal appears, its menu opens and closes |
| 10 | HCG Nexus opens | Needs HCG Nexus 0.6.0~beta1 with *Let HCG Apps Open Nexus* on. Tap the portal › Nexus | the Cover Sheet closes and the Nexus panel opens. Otherwise **D**: *lastAction* says why |
| 11 | Locking hides Portal | Pull down, open the menu, press the side button | gone at once. Wake: nothing on the Lock Screen |
| 12 | Repeated cycles | 10× lock, unlock, pull down, tap the portal, tap outside | always works; never shown while locked |
| 13 | SpringBoard responsive | During all of the above | no freeze, no respring by itself |
| 14 | Kill switch | Create an empty file named `com.hakmicapitalgroup.portal.disabled` in `/var/mobile/Library/Preferences/` (Filza), respring | Settings › HCG Portal shows *Kill switch on*; nothing appears. Delete the file and respring to undo |

**Stop at once** if Portal appears on the locked Lock Screen or something opens after you have locked the iPhone.
Turn Enable off (or use the kill switch), copy the diagnostics and send them.

## If nothing appears at step 7

Copy Diagnostics and send it. The first stage marked ✗ is the failing one:

| First ✗ | Meaning |
|---|---|
| 3 Loaded in SpringBoard | the tweak isn't running in SpringBoard: injection off or blocked, or no respring |
| 7 Engine / 8 Hooks | Portal could not install its hooks (the route lists the paths it tried) |
| 9 iPhone lock state | a lock-state source says locked or is unreadable (raw values shown) |
| 10 Cover Sheet | SpringBoard didn't report the Cover Sheet as visible (raw flags shown) |
| 11 Host and attachment | the Cover Sheet's main page wasn't available (the reason is shown) |
| 12 Frame, visibility, z-order | attached but off screen, hidden, faded or clipped (the culprit is named) |
| 13 Touch path | drawn, but a touch at its centre reaches another view (named) |

## Recovery

- **Turn it off:** Settings › HCG Portal › Enable off.
- **Remove:** uninstall **HCG Portal (Beta)** in Sileo or Zebra, then respring.
- **Safe Mode:** remove it in Sileo or Zebra before you exit Safe Mode.
- **Back to beta 4:** install 0.1.0~beta4 from HCG Repo Candidate (Sileo or Zebra may need it chosen explicitly).
- **SpringBoard keeps crashing:** reboot (Dopamine starts without tweaks), turn *Tweak Injection* off in the Dopamine
  app, jailbreak, uninstall Portal, then turn injection back on.
