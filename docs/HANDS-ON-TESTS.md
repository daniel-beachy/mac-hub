# Hands-on tests

Checks of milestones 1–4 that only a person at the Mac can do: closing the lid, plugging things in, clicking. Do them in one sitting, in this order: about 30 minutes, plus a restart at the end.

**You need:** the charger, a USB stick with nothing important on it, your phone with the Claude app, and a Claude session on the Mac that you can message from the phone. Leave the Mac Hub session open so you can paste the timeline into it at the end.

**Before you start:** plugged in, lid open. Note the time; the timeline at the end starts there.

Write down anything that looks off as you go: wrong wording, an event that's missing, a time that's wrong. That's the useful result.

## 1. The menu (5 min)

Click the Mac Hub icon in the menu bar.

1. Near the top: **"On power: a closed lid stays awake, screen off"** and **"Keep-awake helper: running, holding the Mac awake"**, and **Keep Awake with Lid Closed on Power** has a checkmark.
2. **Jobs: all fine** (or "N need a look"). Open it:
   - every job has a status icon and a line saying when it last ran;
   - click one job: it opens its run in the Claude app or its log file;
   - **Check Now**: the "Checked …" line updates to "just now";
   - **Open the Jobs List**: the jobs list opens.
3. **Recent Events**: the last 20 events, newest first, with times that match the clock. The recorder line shows a size and since when it has recorded.
4. **Send a Test Alert**: a banner appears within a few seconds. Click it: it opens its link. It then shows under **Recent Alerts**.
5. **Copy Timeline for Claude**, then paste into any text box. It's a plain-text timeline of the last few hours. Throw it away; you'll copy a fresh one at the end.
6. **Open Data Folder** opens a Finder window with `recorder.sqlite`, `alerts` and `status` in it.

## 2. Lid closed on the charger (5 min)

1. Plugged in, close the lid. Wait 3 minutes.
   - If AirPods are connected, they disconnect. That's expected: with the lid closed, macOS turns sound and Bluetooth audio off even while it keeps running.
2. While it's closed, message the Claude session from your phone with something that takes a minute (for example "list the 10 biggest files in Downloads"). **Expected:** the reply comes at normal speed, not stalled.
3. Open the lid. In **Recent Events** expect:
   - "Lid closed: dark wake (still running; display, sound and Bluetooth audio off)";
   - "Back to a full wake after 3 min in dark wake".

## 3. Unplug and plug back in with the lid closed (5 min)

1. Plugged in, close the lid. Unplug the charger and wait 1 minute. **Expected:** it really sleeps within a second.
2. Message the Claude session from your phone. **Expected:** the reply stalls; a sleeping Mac only wakes for a few seconds at a time.
3. With the lid still closed, plug the charger back in and wait 2 minutes. **Expected:** it wakes, holds itself awake again, and the stalled reply finishes on your phone.
4. Open the lid. In **Recent Events** expect, in order:
   - "On battery at …%" and "Keep-awake: let go (on battery)";
   - "Going to sleep: lid closed on battery (keep-awake only works on power)";
   - "Charger plugged in (… W)" and "Keep-awake: holding the Mac awake";
   - a wake line, and "Back to a full wake …" when you opened the lid.

## 4. Keep-awake switched off (3 min)

1. In the menu, click **Keep Awake with Lid Closed on Power** to turn it off. The line near the top changes to "Off: a closed lid sleeps normally".
2. Plugged in, close the lid for 1 minute, then open it. **Expected:** "Going to sleep: lid closed" (a real sleep this time, not a dark wake), then a wake line.
3. **Turn the switch back on.** The line goes back to "On power: a closed lid stays awake, screen off". Don't skip this, or the next lid close on power will sleep.

## 5. USB stick (5 min)

Use the USB stick, not a drive that matters.

1. Plugged in, close the lid. Plug in the USB stick. Wait 30 seconds, then open the lid.
   - **Expected:** it doesn't connect. A closed lid locks the Mac, and macOS doesn't connect a new accessory while it's locked (System Settings > Privacy & Security > "Allow accessories to connect"). **Recent Events** shows "Not connected: … (macOS doesn't connect new accessories while the Mac is locked)". Unplug it.
   - Plugged in with the lid open, macOS may ask "Allow accessory to connect?" the first time; allow it.
2. Eject it in Finder, then pull it out.
   - **Expected:** "Unmounted (ejected): …", then "Removed after a clean eject: …".
3. Plug it in again, wait until it shows in Finder, then pull it out **without** ejecting.
   - **Expected:** "Yanked: … disconnected while still mounted". macOS may also show its own "Disk Not Ejected Properly" warning.

## 6. Something else holding the Mac awake (3 min)

1. In Terminal, run `caffeinate -s sleep 90`. It holds the Mac awake for 90 seconds, then quits.
2. Wait 3 minutes. **Expected** in **Recent Events**:
   - "caffeinate (pid …) started keeping the Mac awake";
   - about 90 seconds later, "caffeinate (pid …) stopped keeping the Mac awake, after 1 min" (it checks once a minute, so the times can be off by up to a minute).

## 7. Sleep from the menu (3 min)

1. Apple menu > **Sleep**. Wait 1 minute, then wake it with a key and unlock.
2. **Expected** in **Recent Events**, plugged in with keep-awake on: "Sleep held off: dark wake instead", then "Back to a full wake after 1 min in dark wake". The hold keeps the Mac running even when you choose Sleep; only the display goes off. On battery, or with keep-awake off, it really sleeps: "Going to sleep", then "Woke into a full wake: …".

## 8. Copy the timeline (1 min)

**Copy Timeline for Claude**, and paste it into the Mac Hub Claude session with a note of anything that looked off. Claude checks every step against it, including the ones you couldn't see.

## 9. After your next restart

Restart whenever it suits you; it doesn't have to be the same day.

1. After logging back in, wait a minute, then open **Recent Events**.
2. **Expected:** its first line reads "Previous shutdown: restart or shut down from macOS.", with the time.
3. Plugged in, the menu is back to "On power: a closed lid stays awake, screen off" without you doing anything.
