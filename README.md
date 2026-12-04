# VPN bar widget for Omarchy

One bar icon for every VPN on the machine, with an on/off switch per profile.
New profiles show up automatically and nothing is tied to a single VPN
provider.

Supported backends:

- **NetworkManager**: every VPN profile, including OpenVPN, WireGuard and any
  other NetworkManager VPN plugin (OpenConnect, IPsec, L2TP, Fortinet SSL, …).
- **NetBird**: one entry per NetBird profile (`netbird profile list`).
  Switching runs `netbird up --profile <name>` / `netbird down`. The idle,
  unremovable `default` profile is hidden once named profiles exist.

Plugin ID: `io.github.premiumburger.vpn`

## Requirements

- Omarchy 4.5 or newer (Quattro shell plugins)
- NetworkManager with `nmcli` (for NetworkManager VPN profiles)
- `python3` (runs the read-only `vpn-state.py` helper; standard library only)
- Optional: the NetworkManager VPN plugin for your protocol, for example
  `networkmanager-openvpn` or `networkmanager-openconnect`
- Optional: the [NetBird](https://netbird.io) CLI and daemon

The widget needs no root rights and installs nothing. It only runs `nmcli`,
`netbird` and `python3` as your user.

## Install

    omarchy plugin add https://github.com/PremiumBurger/omarchy-vpn-widget --enable

The icon lands in the right section of the bar. To move it:

    omarchy bar move io.github.premiumburger.vpn --section center

## Usage

| Input        | Action                                                        |
|--------------|---------------------------------------------------------------|
| left click   | panel with an on/off switch per profile                       |
| right click  | quick toggle: all active VPNs off, or most recently used on   |
| middle click | refresh                                                       |
| panel keys   | ↑/↓ select, Enter toggle, r refresh, Esc close                |

Updates are event-driven (`nmcli monitor`), with a fallback poll. While a
NetBird profile exists the widget also polls at least every 10 seconds,
because NetBird runs outside NetworkManager.

## Configure

Both settings are available in the bar widget settings:

| Setting              | Default | Meaning                                      |
|----------------------|---------|----------------------------------------------|
| `refreshIntervalSec` | `30`    | fallback refresh interval in seconds (5–3600) |
| `hideWhenEmpty`      | `false` | hide the icon when no VPN profile exists     |

## Adding VPNs

    nmcli connection import type openvpn   file ~/path/to/profile.ovpn
    nmcli connection import type wireguard file ~/path/to/wg0.conf

For split tunnelling (only the VPN's own networks go through the tunnel):

    nmcli connection modify <name> ipv4.never-default yes ipv6.never-default yes

Add another NetBird network with:

    netbird profile add <name>
    netbird up --profile <name> --management-url https://<server>

Profiles that ask for a password on every connect are not supported by the
switches, because Omarchy runs no NetworkManager secret agent. Store the
secret in the profile instead.

## IPC

    omarchy-shell io.github.premiumburger.vpn status | toggle | quickToggle | refresh
    omarchy-shell io.github.premiumburger.vpn connect <name>
    omarchy-shell io.github.premiumburger.vpn disconnect <name>

## Remove

    omarchy plugin remove io.github.premiumburger.vpn

## Files

- `BarWidget.qml`: bar icon and popup panel
- `Model.js`: pure parsing and label helpers
- `vpn-state.py`: read-only helper that prints all VPN profiles
  (NetworkManager and NetBird) as JSON
- `i18n/`: English and German strings

## License

[MIT](LICENSE)
