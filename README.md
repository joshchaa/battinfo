# battinfo

macOS menu bar readout of live battery charging power against the adapter maximum, drawn as a stacked fraction.

## Install

```
brew tap joshchaa/tap
brew trust joshchaa/tap
brew install battinfo
brew services start battinfo
```

Homebrew 6 refuses to load formulae from third-party taps until they are trusted, hence the second line.

## Menu

```
61W USB-C Power Adapter
In    37.6 W    From     45.2 W
V     11.85 V   A         3.17 A
Chg   45 %      Full in  120 min
Temp  30.8 C    Health   100 %
PD    20V 3.0A  Cyc      6
```

Copy diagnostics puts every field on the clipboard.

## Notes

Reads AppleSmartBattery from the IORegistry directly. One read per 5 seconds, roughly 250 us each. The menu is built only when opened.

PD is the negotiated USB-PD contract. If the adapter advertises a better profile than the one in use, a warning row appears, which usually means a cable or port limit.

Health is NominalChargeCapacity over DesignCapacity, the same ratio Apple reports as Maximum Capacity.

On battery, Full in becomes Empty in, computed as remaining charge over the current draw. This tracks what the machine is doing right now, so it moves around more than the smoothed estimate macOS shows.

## Uninstall

```
brew services stop battinfo
brew uninstall battinfo
```

## License

MIT
