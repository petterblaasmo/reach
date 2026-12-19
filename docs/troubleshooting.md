# Troubleshooting

Click Reach's menu bar icon. The first line says what it's doing or waiting for, and
**Open Privacy & Security…** takes you to the right list in System Settings.

macOS applies permissions when an app starts. After changing one, quit Reach and open
it again.

## The pointer moves to the shared Mac, but typing stays on my Mac

macOS is giving Reach your pointer but not your key presses. Reach notices this,
plays *Funk*, shows a warning icon and keeps control on your Mac. There are two
causes.

**Reach isn't allowed under Input Monitoring.** Open System Settings → Privacy &
Security → Input Monitoring, turn Reach on, then quit and reopen Reach. If it's
already on and the message comes back, turn it off and on again, or remove Reach from
the list with the minus button and add it again.

**A password field has the keyboard.** While an app has a password field focused,
macOS hands key presses to that app only. Reach names the app in its status line.
Click somewhere else in that app, or quit it, and double-tap again. Terminal does the
same while **Secure Keyboard Entry** is ticked in its Terminal menu.

If no password field is in sight, an app has left secure input on by mistake. This
shows which process holds it:

```sh
ioreg -l -w 0 | grep -o 'SecureInputPID[^,]*'
ps -p <that number>
```

Quit that app. If it's `loginwindow`, locking the screen and unlocking it usually
clears it.

## "Allow Reach under Accessibility and Input Monitoring" doesn't go away

Reach is listed and turned on, but macOS doesn't recognise it. This happens when the
entry was made by a differently signed build, for example one you built yourself.
Remove Reach from both lists with the minus button, reopen it and allow it again.

## The shared Mac isn't found

- Allow Reach under Privacy & Security → Local Network.
- Both Macs need to be on the same network. Guest Wi-Fi and some office networks keep
  devices from seeing each other.
- Choose **Connect to address…** and type the shared Mac's IP address or
  `name.local`. The name is at the bottom of System Settings → General → Sharing on
  the shared Mac.
- If the shared Mac's firewall is on, let Reach accept incoming connections. It
  listens on TCP port 52741.

## "…rejected the shared key"

The key differs between the two Macs. Choose **Change shared key…** on both and type
the same one. It's case-sensitive.

## Connected, but nothing happens on the shared Mac

Reach on the shared Mac needs Accessibility. Its menu says so when it's missing.
Allow it, then quit and reopen Reach there.

## I can't see the shared Mac's screen

**Show Shared Mac's Screen** is greyed out until the shared Mac allows it. There, tick
**Let Others See This Screen** in Reach's menu, allow Reach under Privacy & Security →
Screen Recording, then quit and reopen Reach. Both Macs need a version that has this.

If it used to work, macOS may be asking on the shared Mac whether Reach can go on
recording the screen, which it does about once a month. Someone has to answer there.

A locked shared Mac can't show its screen. Use macOS's own Screen Sharing to unlock it.

## Shortcuts like ⌘-Tab act on my Mac instead

Reach forwards the common system shortcuts: app and window switching, Mission
Control, Spaces, Spotlight, screenshots, Launchpad, Notification Center and input
source. Others stay on your Mac, and so do the media keys.

## My Mac's shortcuts stopped working

Reach switches your system shortcuts off while you're in control and back on
afterwards. If it was force-quit while in control, open it again: it restores them
when it starts.

## Pinch and swipe don't work on the shared Mac

Gestures need the same major macOS version on both Macs. Pointer, clicks, scrolling
and typing work across versions.

## It feels laggy

Reach adds well under a millisecond to your input, and 10–20 ms to the screen view, so
lag comes from the network. Wi-Fi is usually
fine but spikes when it's busy. Ethernet, or a Thunderbolt cable between the Macs
(it shows up as Thunderbolt Bridge), takes it away.

## Reach doesn't update itself

- **Update Automatically** needs a tick in Reach's menu.
- Reach has to be somewhere it can replace itself, which the Applications folder is
  for an administrator. If you opened it straight from Downloads, or your account
  isn't an administrator, choose **Check for Updates…**: it says what stopped it and
  offers the download page.
- A copy you built yourself doesn't update, and doesn't show the two menu items.
- Version 0.1.0 has no updater. Install a newer version by hand once.

## Still stuck?

[Open an issue](https://github.com/petterblaasmo/reach/issues) with your macOS
version on both Macs and the first line of Reach's menu on each.
