---
title: mosh isn't connecting
description: Find out why a Host uses SSH instead of mosh, and fix it. The Host's page names the reason and the step that fixes it.
category: troubleshooting
order: 20
keywords: [udp, mosh-server, ssh badge, firewall, locale, utf-8, retest, test mosh]
related: [mosh, cant-connect, reconnecting, host-page]
---

If mosh can't work on a Host, Waycar keeps your agents on SSH, so nothing breaks. You lose mosh's roaming across network changes. The Host's page tells you why it uses SSH and what to do about it.

## See why a Host uses SSH

1. Tap **Hosts**, then tap the Host.
2. Look under **Mosh**. **Current Connection** shows **MOSH** or **SSH**.
3. On **SSH**, the line below it says why, with the step that fixes it.

After you fix the Host, tap **Test Mosh Support**. When the test passes, open agent terminals move over to mosh. If you don't tap it, Waycar checks again the next time it connects to the Host.

When the Host isn't connected, **Test Mosh Support** runs the same test over a connection of its own, and Waycar goes by its answer the next time it connects.

## Mosh isn't installed on this Host

Waycar found no `mosh-server` on the Host. Install mosh there. On Debian or Ubuntu:

```sh
sudo apt install mosh
```

On a Mac, run `brew install mosh`. Packages for other systems are at [mosh.org](https://mosh.org/#getting). Waycar also looks in Homebrew's folders and in `~/.local/bin`, so there's no PATH to set up.

## This Host has no UTF-8 locale for mosh

mosh-server only starts with a UTF-8 locale. Waycar asks for `en_US.UTF-8` when the Host has it, and `C.UTF-8` when it doesn't, which covers most minimal Linux and Docker images. If the Host has neither, add one. On Ubuntu:

```sh
sudo locale-gen en_US.UTF-8
```

## Mosh can't get through on this network

mosh-server started, but its UDP traffic never reached your phone. SSH works, so something on the way blocks UDP.

- Open the Host's firewall to mosh's UDP ports, 60000 to 61000 by default (per mosh.org).
- If the Host is behind a router, forward those UDP ports to it.
- Some networks block UDP, such as some office or hotel Wi-Fi. Try again from another network.

Waycar remembers this per Host and per network for a day, so a network that blocks UDP goes straight to SSH next time. After you open the ports, tap **Test Mosh Support**.

## mosh-server didn't start on this Host

mosh-server is installed but quit before it was ready. Run `mosh-server new` on the Host to see its error. While the Host isn't connected, **Test Mosh Support** also shows the last lines it printed.

## Other messages

- **Mosh hasn't been tested on this network yet.** Waycar tests mosh soon after it connects. Tap **Test Mosh Support** to test it now.
- **You chose SSH for this Host.** You tapped **Use SSH Instead** after a mosh session ended. Tap **Test Mosh Support** to try mosh again.
- **Mosh didn't work on this connection.** A mosh session failed, or the test couldn't finish. Tap **Test Mosh Support** to try again.
- **Waycar doesn't use mosh with this Host's runtime yet.** A Host with only herdr-core, Codex or OpenCode doesn't use mosh yet, so there's nothing to test.
- **Couldn't run the mosh test.** Waycar couldn't reach the Host to test it. The reason shows below the message.

## Test while you edit a Host

While editing a Host, **Test Mosh on this Host** runs the test with the details in the form. It reads **Mosh works on this Host**, one of the reasons above, or **Could not connect to test.** with a reason. When you haven't changed how Waycar reaches the Host, the Host's badge and its agent sessions follow the answer. It only works for a Host whose key Waycar already trusts. If it says "The host key is not trusted", save the Host, trust its key on its [page](/help/host-page), and test there. On a disabled Host the button is off: "This Host is disabled. Turn it on to test mosh."

## Using a Jump Host?

mosh's UDP doesn't go through the Jump Host. Your phone sends it straight to the Host's address as you entered it, so that address must be reachable over UDP from where you are. If it isn't, expect agents to use SSH.

## Good to know

- There's no local echo prediction on mosh. Letters you type straight into the terminal appear once your Host sends them back. The Composer isn't affected.
- More about how Waycar uses mosh: [mosh](/help/mosh).
